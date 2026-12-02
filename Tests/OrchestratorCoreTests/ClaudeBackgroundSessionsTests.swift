import XCTest
@testable import OrchestratorCore

/// `ClaudeBackgroundSessions.liveJobID` against a fake Claude home's
/// `sessions/<pid>.json` registry, and the `claude attach` command it feeds.
final class ClaudeBackgroundSessionsTests: XCTestCase {
    private var home: String!

    override func setUpWithError() throws {
        home = (NSTemporaryDirectory() as NSString).appendingPathComponent("bg-sessions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: home + "/sessions", withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: home)
    }

    private func register(pid: Int32, sessionID: String, kind: String, jobID: String?) throws {
        var entry: [String: Any] = ["pid": pid, "sessionId": sessionID, "kind": kind, "cwd": "/tmp"]
        if let jobID { entry["jobId"] = jobID }
        let data = try JSONSerialization.data(withJSONObject: entry)
        try data.write(to: URL(fileURLWithPath: home + "/sessions/\(pid).json"))
    }

    func testLiveBackgroundSessionYieldsItsJobID() throws {
        try register(pid: 42, sessionID: "9fd131c1-f67a", kind: "bg", jobID: "9fd131c1")
        XCTAssertEqual(ClaudeBackgroundSessions.liveJobID(sessionID: "9fd131c1-f67a", configDir: home, isAlive: { _ in true }), "9fd131c1")
    }

    func testDeadProcessIsIgnored() throws {
        try register(pid: 42, sessionID: "s", kind: "bg", jobID: "j")
        XCTAssertNil(ClaudeBackgroundSessions.liveJobID(sessionID: "s", configDir: home, isAlive: { _ in false }))
    }

    func testInteractiveSessionIsNotAttached() throws {
        try register(pid: 42, sessionID: "s", kind: "interactive", jobID: nil)
        XCTAssertNil(ClaudeBackgroundSessions.liveJobID(sessionID: "s", configDir: home, isAlive: { _ in true }))
    }

    func testOtherSessionIsIgnored() throws {
        try register(pid: 42, sessionID: "other", kind: "bg", jobID: "j")
        XCTAssertNil(ClaudeBackgroundSessions.liveJobID(sessionID: "s", configDir: home, isAlive: { _ in true }))
    }

    func testAttachCommandKeepsProfileAndNoHandoff() {
        let cmd = ClaudeTerminal.attachCommand(jobID: "9fd131c1", configDir: "/p/x")
        XCTAssertEqual(cmd, "env CLAUDE_CODE_DISABLE_BG_EXIT_HANDOFF=1 CLAUDE_CONFIG_DIR='/p/x' 'claude' 'attach' '9fd131c1'")
    }
}
