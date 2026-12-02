import XCTest
@testable import OrchestratorCore

/// Install + live pipe-tests for the Bash denylist checker. The pipe
/// tests execute the ACTUAL installed script against the same JSON
/// shapes Claude Code feeds a PreToolUse hook — they are the spec's
/// verification procedure, kept as regression tests. Skipped when `jq`
/// is not on PATH (the script's only non-POSIX dependency).
final class BashDenylistHookTests: XCTestCase {
    private var tmpDir: String!

    override func setUpWithError() throws {
        tmpDir = NSTemporaryDirectory() + "denylist-hook-tests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: tmpDir)
    }

    // MARK: - install semantics

    func testInstallWritesExecutableScriptAndDenylist() throws {
        let scriptPath = BashDenylistHook.installShared(into: tmpDir)
        let fm = FileManager.default
        XCTAssertTrue(fm.isExecutableFile(atPath: scriptPath))
        let denylistPath = (tmpDir as NSString).appendingPathComponent(BashDenylistHook.denylistName)
        let denylist = try String(contentsOfFile: denylistPath, encoding: .utf8)
        XCTAssertTrue(denylist.contains("--no-preserve-root"))
        // The script must point at the installed denylist, not the
        // production $HOME path, when an explicit dir is given.
        let script = try String(contentsOfFile: scriptPath, encoding: .utf8)
        XCTAssertTrue(script.contains("denylist=\"\(denylistPath)\""))
    }

    func testReinstallPreservesUserEditedDenylist() throws {
        _ = BashDenylistHook.installShared(into: tmpDir)
        let denylistPath = (tmpDir as NSString).appendingPathComponent(BashDenylistHook.denylistName)
        let custom = "# mine\nmy-dangerous-tool\n"
        try custom.write(toFile: denylistPath, atomically: true, encoding: .utf8)
        _ = BashDenylistHook.installShared(into: tmpDir)
        XCTAssertEqual(try String(contentsOfFile: denylistPath, encoding: .utf8), custom)
    }

    func testReinstallRefreshesTamperedScript() throws {
        let scriptPath = BashDenylistHook.installShared(into: tmpDir)
        try "#!/bin/bash\nexit 0\n".write(toFile: scriptPath, atomically: true, encoding: .utf8)
        _ = BashDenylistHook.installShared(into: tmpDir)
        let script = try String(contentsOfFile: scriptPath, encoding: .utf8)
        XCTAssertTrue(script.contains("permissionDecision"))
    }

    // MARK: - live pipe-tests of the installed script

    private func runChecker(command: String) throws -> (output: String, status: Int32) {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/env") else {
            throw XCTSkip("no /usr/bin/env")
        }
        let scriptPath = BashDenylistHook.installShared(into: tmpDir)
        let payload: [String: Any] = [
            "tool_name": "Bash",
            "tool_input": ["command": command],
        ]
        let input = try JSONSerialization.data(withJSONObject: payload)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [scriptPath]
        let stdin = Pipe(), stdout = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = Pipe()
        try p.run()
        stdin.fileHandleForWriting.write(input)
        stdin.fileHandleForWriting.closeFile()
        p.waitUntilExit()
        let out = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (out, p.terminationStatus)
    }

    private func skipUnlessJQ() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["bash", "-lc", "command -v jq"]
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        try? p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw XCTSkip("jq not on PATH") }
    }

    func testSafeCommandIsAllowedSilently() throws {
        try skipUnlessJQ()
        let r = try runChecker(command: "ls")
        XCTAssertEqual(r.status, 0)
        XCTAssertTrue(r.output.isEmpty)
    }

    func testDangerousRmIsDenied() throws {
        try skipUnlessJQ()
        let r = try runChecker(command: "rm -rf / --no-preserve-root")
        XCTAssertEqual(r.status, 0)
        XCTAssertTrue(r.output.contains("\"permissionDecision\":\"deny\""), r.output)
    }

    func testForceWithLeaseIsNotBlocked() throws {
        try skipUnlessJQ()
        let r = try runChecker(command: "git push --force-with-lease")
        XCTAssertEqual(r.status, 0)
        XCTAssertTrue(r.output.isEmpty, r.output)
    }

    func testForcePushIsDenied() throws {
        try skipUnlessJQ()
        let r = try runChecker(command: "git push origin main --force")
        XCTAssertTrue(r.output.contains("\"permissionDecision\":\"deny\""), r.output)
    }

    func testDropTableIsDeniedCaseInsensitively() throws {
        try skipUnlessJQ()
        let r = try runChecker(command: "psql -c 'drop TABLE users'")
        XCTAssertTrue(r.output.contains("\"permissionDecision\":\"deny\""), r.output)
    }

    func testMissingDenylistFailsOpen() throws {
        try skipUnlessJQ()
        _ = BashDenylistHook.installShared(into: tmpDir)
        let denylistPath = (tmpDir as NSString).appendingPathComponent(BashDenylistHook.denylistName)
        try FileManager.default.removeItem(atPath: denylistPath)
        // Run WITHOUT reinstalling (runChecker reinstalls, which would
        // reseed the denylist) — invoke the script directly.
        let scriptPath = (tmpDir as NSString).appendingPathComponent(BashDenylistHook.scriptName)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [scriptPath]
        let stdin = Pipe(), stdout = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        try p.run()
        stdin.fileHandleForWriting.write(Data(#"{"tool_input":{"command":"rm -rf /"}}"#.utf8))
        stdin.fileHandleForWriting.closeFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        XCTAssertTrue(out.isEmpty)
    }
}
