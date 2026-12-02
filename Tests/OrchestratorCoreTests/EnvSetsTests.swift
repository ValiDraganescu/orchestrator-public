import Foundation
import XCTest
@testable import OrchestratorCore

/// Per-project env sets: `.env` parsing, name rules, persistence (additive
/// optionals), and the spawn contract — a terminal stamps the project's
/// active set at its first spawn and keeps it; switching one terminal
/// leaves every other alone. Variables go through an in-memory vault, so
/// the real Keychain is never touched.
@MainActor
final class EnvSetsTests: XCTestCase {
    private var store: TerminalStore!
    private var repo: URL!

    override func setUp() async throws {
        try await super.setUp()
        TestNamespaceIsolation.activate()
        EnvSetVault.storage = InMemoryEnvSetStorage()
        EnvSetVault.resetCache()
        repo = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("env-sets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        store = TerminalStore()
    }

    override func tearDown() async throws {
        for root in store.roots { for s in root.children { s.terminate() } }
        if let repo { try? FileManager.default.removeItem(at: repo) }
        store = nil
        EnvSetVault.resetCache()
        try await super.tearDown()
    }

    private func makeRoot() -> RootProject {
        let root = RootProject(id: UUID(), cwd: repo.path, defaultBranch: nil)
        store.roots.append(root)
        return root
    }

    // MARK: Parsing and names

    func testParseDotEnv() {
        let text = """
        # comment
        export API_URL=https://x.test
        TOKEN="a b\\nc"
        SINGLE='raw $VAL'
        PLAIN=v # trailing comment
        not an assignment
        1BAD=x
        EMPTY=
        """
        let vars = EnvVar.parseDotEnv(text)
        XCTAssertEqual(vars.map(\.name), ["API_URL", "TOKEN", "SINGLE", "PLAIN", "EMPTY"])
        XCTAssertEqual(vars.map(\.value), ["https://x.test", "a b\nc", "raw $VAL", "v", ""])
    }

    func testNamesAndReservedVariables() {
        XCTAssertTrue(EnvSet.isValidName("_A1"))
        XCTAssertFalse(EnvSet.isValidName("1A"))
        XCTAssertFalse(EnvSet.isValidName("A-B"))
        XCTAssertFalse(EnvSet.isValidName(""))
        let env = EnvVar.environment([
            EnvVar(name: "A", value: "1"),
            EnvVar(name: "ORCHESTRATOR_SOCKET", value: "/evil"),
            EnvVar(name: "bad-name", value: "x"),
            EnvVar(name: "A", value: "2"),
        ])
        XCTAssertEqual(env, ["A": "2"], "reserved and invalid names are dropped; the last duplicate wins")
    }

    func testChoicePersistedRoundTrip() {
        let id = UUID()
        XCTAssertEqual(EnvSetChoice(persisted: EnvSetChoice.set(id).persisted), .set(id))
        XCTAssertEqual(EnvSetChoice(persisted: "none"), EnvSetChoice.none)
        XCTAssertNil(EnvSetChoice(persisted: nil))
        XCTAssertNil(EnvSetChoice(persisted: "garbage"))
    }

    func testEnvSetVarsReachTheEnvBlockAndOverrideDefaults() {
        let block = Shell.defaultEnvironment(projectSocketPath: "/tmp/s.sock")
        let merged = TerminalSession.applyEnvOverrides(block, overrides: ["API_KEY": "k", "TERM": "dumb"])
        XCTAssertTrue(merged.contains("API_KEY=k"))
        XCTAssertTrue(merged.contains("TERM=dumb"))
        XCTAssertFalse(merged.contains("TERM=xterm-256color"))
    }

    // MARK: Persistence

    func testFieldsAreAdditive() throws {
        let legacy = #"{"id":"\#(UUID().uuidString)","cwd":"/tmp/p","children":[{"id":"\#(UUID().uuidString)","children":[]}]}"#
        let old = try JSONDecoder().decode(PersistedRootV5.self, from: Data(legacy.utf8))
        XCTAssertNil(old.envSets)
        XCTAssertNil(old.activeEnvSetID)
        XCTAssertNil(old.children.first?.envSet)

        let set = EnvSet(name: "stage")
        let root = PersistedRootV5(id: UUID(), cwd: "/tmp/p", envSets: [set], activeEnvSetID: set.id)
        let back = try JSONDecoder().decode(PersistedRootV5.self, from: JSONEncoder().encode(root))
        XCTAssertEqual(back.envSets, [set])
        XCTAssertEqual(back.activeEnvSetID, set.id)
    }

    func testVariableValuesNeverReachStateJSON() throws {
        let root = makeRoot()
        let set = store.addEnvSet(named: "prod", vars: [EnvVar(name: "SECRET", value: "hunter2")], to: root)
        store.setActiveEnvSet(set.id, for: root)
        let data = try JSONEncoder().encode(TerminalStore.serializeRoot(root))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains(set.id.uuidString))
        XCTAssertFalse(text.contains("hunter2"))
        XCTAssertFalse(text.contains("SECRET"))
    }

    // MARK: Spawn contract

    func testNewTerminalStampsTheActiveSetAndKeepsItWhenTheProjectSwitches() {
        let root = makeRoot()
        let local = store.addEnvSet(named: "local", vars: [EnvVar(name: "API", value: "http://localhost")], to: root)
        let stage = store.addEnvSet(named: "stage", vars: [EnvVar(name: "API", value: "https://stage")], to: root)
        store.setActiveEnvSet(local.id, for: root)

        let first = store.addChild(ofRoot: root, autoSelect: false)
        XCTAssertEqual(first.envSetChoice, .set(local.id))
        XCTAssertEqual(first.envSetEnvironment, ["API": "http://localhost"])

        store.setActiveEnvSet(stage.id, for: root)
        let second = store.addChild(ofRoot: root, autoSelect: false)
        XCTAssertEqual(second.envSetEnvironment, ["API": "https://stage"])
        XCTAssertEqual(first.envSetChoice, .set(local.id), "a started terminal keeps its set")

        // A restart of the first one (app relaunch, resume) still uses local.
        first.terminate()
        store.resumeIfPaused(first)
        XCTAssertEqual(first.envSetEnvironment, ["API": "http://localhost"])
    }

    func testNoActiveSetInjectsNothingAndStampsNone() {
        let root = makeRoot()
        store.addEnvSet(named: "local", vars: [EnvVar(name: "API", value: "x")], to: root)
        let s = store.addChild(ofRoot: root, autoSelect: false)
        XCTAssertEqual(s.envSetChoice, EnvSetChoice.none)
        XCTAssertTrue(s.envSetEnvironment.isEmpty)
    }

    func testSwitchingOneTerminalRestartsOnlyThatOne() {
        let root = makeRoot()
        let local = store.addEnvSet(named: "local", vars: [EnvVar(name: "API", value: "l")], to: root)
        let prod = store.addEnvSet(named: "prod", vars: [EnvVar(name: "API", value: "p")], to: root)
        store.setActiveEnvSet(local.id, for: root)
        let a = store.addChild(ofRoot: root, autoSelect: false)
        let b = store.addChild(ofRoot: root, autoSelect: false)
        let bView = b.view

        store.switchEnvSet(of: a, to: .set(prod.id))

        XCTAssertEqual(a.envSetChoice, .set(prod.id))
        XCTAssertEqual(a.envSetEnvironment, ["API": "p"])
        XCTAssertTrue(a.isRunning, "the switched terminal is restarted, not left dead")
        XCTAssertEqual(b.envSetEnvironment, ["API": "l"])
        XCTAssertTrue(b.view === bView, "the other terminal's process is untouched")
        XCTAssertEqual(root.activeEnvSetID, local.id, "the project's active set does not move")
        XCTAssertEqual(root.children.count, 2)
    }

    func testDeletingASetClearsActiveAndItsTerminalsGetNothingOnRespawn() {
        let root = makeRoot()
        let set = store.addEnvSet(named: "local", vars: [EnvVar(name: "API", value: "l")], to: root)
        store.setActiveEnvSet(set.id, for: root)
        let s = store.addChild(ofRoot: root, autoSelect: false)
        store.deleteEnvSet(set.id, from: root)
        XCTAssertNil(root.activeEnvSetID)
        XCTAssertNil(EnvSetVault.storage.read(set.id))
        s.terminate()
        store.resumeIfPaused(s)
        XCTAssertTrue(s.envSetEnvironment.isEmpty)
    }

    /// The value reaches a real PTY process through its environment: the
    /// command only names the variable.
    func testValueReachesTheProcessEnvironment() throws {
        let out = repo.appendingPathComponent("out.txt").path
        let s = TerminalSession(projectID: UUID(), projectSocketPath: "/tmp/none.sock", initialCwd: repo.path)
        s.envSetEnvironment = ["ORC_ENVSET_PROBE": "s3cr3t value"]
        s.runExecCommand = "printenv ORC_ENVSET_PROBE > '\(out)'"
        s.resume(onCwdChange: { _ in }, onTerminate: {})
        defer { s.terminate() }
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, (try? String(contentsOfFile: out, encoding: .utf8))?.isEmpty ?? true {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(try String(contentsOfFile: out, encoding: .utf8), "s3cr3t value\n")
    }

    func testNamesAreUniquePerProject() {
        let root = makeRoot()
        store.addEnvSet(named: "local", to: root)
        let dup = store.addEnvSet(named: "Local", to: root)
        XCTAssertEqual(dup.name, "Local 2")
    }
}
