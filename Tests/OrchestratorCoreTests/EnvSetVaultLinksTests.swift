import Foundation
import XCTest
@testable import OrchestratorCore

/// Env set variables linked to Passwords entries ("Shared with projects")
/// and the env set a run configuration picks: the copy kept current while
/// the vault is unlocked and kept while it is locked, unsharing empties it,
/// an uncopied link injects nothing, and a run's ad hoc variables override
/// its env set's. In-memory env vault, temp `vault-shares.json`.
@MainActor
final class EnvSetVaultLinksTests: XCTestCase {
    private var store: TerminalStore!
    private var repo: URL!
    private var shares: VaultShares!
    private var sharesFile: URL!

    override func setUp() async throws {
        try await super.setUp()
        TestNamespaceIsolation.activate()
        EnvSetVault.storage = InMemoryEnvSetStorage()
        EnvSetVault.resetCache()
        repo = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("env-links-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        sharesFile = repo.appendingPathComponent("vault-shares.json")
        shares = VaultShares(fileURL: sharesFile)
        store = TerminalStore()
    }

    override func tearDown() async throws {
        for root in store.roots { for s in root.children { s.terminate() } }
        for run in store.runs { run.stop() }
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

    private let github = VaultEntryValues(title: "GitHub", username: "vali", password: "pw-1",
                                          url: "https://github.com", custom: ["token": "ghp_x"])

    private func linked(_ name: String, _ field: VaultField, entry: String = "E1", value: String = "") -> EnvVar {
        EnvVar(name: name, value: value, link: EnvVarLink(entryID: entry, field: field, entryTitle: "old title"))
    }

    // MARK: Model

    func testLinkRoundTripsAndOldVariablesDecode() throws {
        let v = linked("TOKEN", .custom("token"), value: "ghp_x")
        let back = try JSONDecoder().decode(EnvVar.self, from: JSONEncoder().encode(v))
        XCTAssertTrue(back.sameContent(as: v))
        let json = String(decoding: try JSONEncoder().encode(v), as: UTF8.self)
        XCTAssertTrue(json.contains(#""field":"custom:token""#), json)

        let old = try JSONDecoder().decode(EnvVar.self, from: Data(#"{"name":"A","value":"1"}"#.utf8))
        XCTAssertNil(old.link)
        XCTAssertEqual(VaultField(encoded: "password"), .password)
        XCTAssertNil(VaultField(encoded: "totp"))
    }

    func testALinkNeverCopiedIsNotInjected() {
        let env = EnvVar.environment([
            linked("DB_PASSWORD", .password),
            linked("API_TOKEN", .custom("token"), value: "ghp_x"),
            EnvVar(name: "EMPTY_TYPED", value: ""),
        ])
        XCTAssertEqual(env, ["API_TOKEN": "ghp_x", "EMPTY_TYPED": ""])
    }

    // MARK: Copying values

    func testUnlockedVaultCopiesSharedValuesAndRefreshesTitles() {
        let root = makeRoot()
        let set = store.addEnvSet(named: "dev", vars: [
            linked("DB_PASSWORD", .password), linked("TOKEN", .custom("token")), EnvVar(name: "PLAIN", value: "p"),
        ], to: root)
        shares.setShared(true, entryID: "E1", projectID: root.id)

        XCTAssertEqual(store.refreshVaultLinkedVars(shares: shares, lookup: { $0 == "E1" ? self.github : nil }), 1)
        let vars = EnvSetVault.vars(set.id)
        XCTAssertEqual(vars.map(\.value), ["pw-1", "ghp_x", "p"])
        XCTAssertEqual(vars[0].link?.entryTitle, "GitHub")
        XCTAssertEqual(EnvSetVault.environment(set.id), ["DB_PASSWORD": "pw-1", "TOKEN": "ghp_x", "PLAIN": "p"])
        XCTAssertEqual(EnvSetVault.storage.read(set.id)?.first?.value, "pw-1", "the copy is in the set's Keychain item")

        XCTAssertEqual(store.refreshVaultLinkedVars(shares: shares, lookup: { _ in self.github }), 0,
                       "nothing changed: no Keychain write")
    }

    func testLockedVaultKeepsCopiesButUnsharingEmptiesThem() {
        let root = makeRoot()
        let set = store.addEnvSet(named: "dev", vars: [linked("DB_PASSWORD", .password, value: "pw-1")], to: root)
        shares.setShared(true, entryID: "E1", projectID: root.id)

        XCTAssertEqual(store.refreshVaultLinkedVars(shares: shares, lookup: nil), 0)
        XCTAssertEqual(EnvSetVault.environment(set.id), ["DB_PASSWORD": "pw-1"], "spawns work with the vault locked")

        shares.setShared(false, entryID: "E1", projectID: root.id)
        XCTAssertEqual(store.refreshVaultLinkedVars(shares: shares, lookup: nil), 1)
        XCTAssertEqual(EnvSetVault.vars(set.id).first?.value, "")
        XCTAssertNotNil(EnvSetVault.vars(set.id).first?.link, "the link stays, so sharing again refills it")
        XCTAssertTrue(EnvSetVault.environment(set.id).isEmpty)
    }

    func testSharingIsPerProject() {
        let a = makeRoot()
        let b = makeRoot()
        let setA = store.addEnvSet(named: "dev", vars: [linked("P", .password)], to: a)
        let setB = store.addEnvSet(named: "dev", vars: [linked("P", .password)], to: b)
        shares.setShared(true, entryID: "E1", projectID: a.id)
        store.refreshVaultLinkedVars(shares: shares, lookup: { _ in self.github })
        XCTAssertEqual(EnvSetVault.environment(setA.id), ["P": "pw-1"])
        XCTAssertTrue(EnvSetVault.environment(setB.id).isEmpty, "an entry not shared with b never reaches b")
    }

    func testDeletedEntryOrMissingFieldEmptiesTheCopy() {
        let root = makeRoot()
        let set = store.addEnvSet(named: "dev", vars: [
            linked("P", .password, value: "pw-1"), linked("T", .custom("gone"), value: "old"),
        ], to: root)
        shares.setShared(true, entryID: "E1", projectID: root.id)
        store.refreshVaultLinkedVars(shares: shares, lookup: { _ in self.github })
        XCTAssertEqual(EnvSetVault.vars(set.id).map(\.value), ["pw-1", ""])
        store.refreshVaultLinkedVars(shares: shares, lookup: { _ in nil })
        XCTAssertEqual(EnvSetVault.vars(set.id).map(\.value), ["", ""])
    }

    func testRunningTerminalSeesChangedValues() {
        let root = makeRoot()
        let set = store.addEnvSet(named: "dev", vars: [linked("P", .password, value: "pw-0")], to: root)
        store.setActiveEnvSet(set.id, for: root)
        shares.setShared(true, entryID: "E1", projectID: root.id)
        let s = store.addChild(ofRoot: root, autoSelect: false)
        XCTAssertFalse(store.envSetValuesChanged(of: s))

        store.refreshVaultLinkedVars(shares: shares, lookup: { _ in self.github })
        XCTAssertTrue(store.envSetValuesChanged(of: s), "the password changed after it started")
        store.restartWithCurrentEnvSet(s)
        XCTAssertEqual(s.envSetEnvironment, ["P": "pw-1"])
        XCTAssertFalse(store.envSetValuesChanged(of: s))
    }

    // MARK: Shares file

    func testSharesPersistAndAnUnreadableFileIsNeverOverwritten() throws {
        let project = UUID()
        shares.setShared(true, entryID: "E1", projectID: project)
        XCTAssertEqual(VaultShares(fileURL: sharesFile).projects(sharing: "E1"), [project])
        XCTAssertEqual(VaultShares(fileURL: sharesFile).entries(sharedWith: project), ["E1"])

        try Data("not json".utf8).write(to: sharesFile)
        let broken = VaultShares(fileURL: sharesFile)
        broken.setShared(true, entryID: "E2", projectID: project)
        XCTAssertEqual(try String(contentsOf: sharesFile, encoding: .utf8), "not json")
    }

    // MARK: Run configurations

    func testRunConfigPicksItsEnvSetByName() throws {
        let root = makeRoot()
        let dev = store.addEnvSet(named: "dev", vars: [EnvVar(name: "API", value: "dev")], to: root)
        store.addEnvSet(named: "Staging", vars: [EnvVar(name: "API", value: "stage")], to: root)
        store.setActiveEnvSet(dev.id, for: root)

        XCTAssertEqual(store.runEnvSetEnvironment(forProjectID: root.id, envSet: nil), ["API": "dev"])
        XCTAssertEqual(store.runEnvSetEnvironment(forProjectID: root.id, envSet: "staging"), ["API": "stage"])
        XCTAssertEqual(store.runEnvSetEnvironment(forProjectID: root.id, envSet: RunConfig.noEnvSet), [:])
        XCTAssertEqual(store.runEnvSetEnvironment(forProjectID: root.id, envSet: "prod"), [:])
        XCTAssertEqual(store.addEnvSet(named: "none", to: root).name, "none 2", "\"none\" is the run config's no-set value")

        let legacy = try JSONDecoder().decode(RunConfig.self, from: Data(
            #"{"id":"\#(UUID().uuidString)","name":"dev","command":"make","env":{"A":"1"}}"#.utf8))
        XCTAssertNil(legacy.envSet, "existing configs keep the project's active set")
        let cfg = RunConfig(name: "x", command: "y", envSet: "Staging")
        XCTAssertEqual(try JSONDecoder().decode(RunConfig.self, from: JSONEncoder().encode(cfg)).envSet, "Staging")
    }

    /// A real run process: the env set's variables, with the config's ad
    /// hoc variables overriding one of the same name.
    func testRunAdHocVariablesOverrideItsEnvSet() throws {
        let root = makeRoot()
        store.addEnvSet(named: "stage", vars: [
            EnvVar(name: "ORC_RUN_API", value: "from-set"), EnvVar(name: "ORC_RUN_ONLY_SET", value: "set"),
        ], to: root)
        let out = repo.appendingPathComponent("run.txt").path
        let cfg = RunConfig(name: "probe",
                            command: "printf '%s %s' \"$ORC_RUN_API\" \"$ORC_RUN_ONLY_SET\" > '\(out)'",
                            env: ["ORC_RUN_API": "ad-hoc"], envSet: "stage")
        _ = try store.startRun(projectRoot: repo.path, config: cfg)
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, (try? String(contentsOfFile: out, encoding: .utf8))?.isEmpty ?? true {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(try String(contentsOfFile: out, encoding: .utf8), "ad-hoc set")
    }
}
