import XCTest
@testable import OrchestratorCore

/// Pure-function tests for `ClaudeTerminal.launchCommand`'s fork branch —
/// the Team "Fork" action launches `claude --resume <id> --fork-session …`
/// so Claude Code seeds a fresh session from a source conversation's history
/// without touching the source. These assert on the emitted command string;
/// no PTY, no spawn.
final class ClaudeLaunchCommandForkTests: XCTestCase {

    func testForkEmitsResumePlusForkSession() {
        let cmd = ClaudeTerminal.launchCommand(resumeID: nil, forkFromID: "abc-123")
        // `--resume <id> --fork-session` must appear, in order, before the
        // base flags.
        XCTAssertTrue(cmd.contains("--resume"), "expected --resume in: \(cmd)")
        XCTAssertTrue(cmd.contains("abc-123"), "expected fork id in: \(cmd)")
        XCTAssertTrue(cmd.contains("--fork-session"), "expected --fork-session in: \(cmd)")
        let resumeRange = cmd.range(of: "--resume")!
        let forkRange = cmd.range(of: "--fork-session")!
        XCTAssertLessThan(resumeRange.lowerBound, forkRange.lowerBound,
                          "--resume must precede --fork-session: \(cmd)")
    }

    func testForkIDTakesPrecedenceOverResumeID() {
        // When both are supplied, the fork id wins and the plain resume id is
        // never emitted (a fork must not append to the source's transcript by
        // resuming it directly).
        let cmd = ClaudeTerminal.launchCommand(resumeID: "plain-resume", forkFromID: "fork-src")
        XCTAssertTrue(cmd.contains("fork-src"), "fork id should be used: \(cmd)")
        XCTAssertTrue(cmd.contains("--fork-session"), "fork branch should be taken: \(cmd)")
        XCTAssertFalse(cmd.contains("plain-resume"), "plain resume id must not appear when forking: \(cmd)")
    }

    func testNoForkNoForkSessionFlag() {
        // A normal resume (or fresh launch) never emits --fork-session.
        let resumed = ClaudeTerminal.launchCommand(resumeID: "normal-id", forkFromID: nil)
        XCTAssertTrue(resumed.contains("normal-id"))
        XCTAssertFalse(resumed.contains("--fork-session"), "plain resume must not fork: \(resumed)")

        let fresh = ClaudeTerminal.launchCommand(resumeID: nil, forkFromID: nil)
        XCTAssertFalse(fresh.contains("--resume"), "fresh launch must not resume: \(fresh)")
        XCTAssertFalse(fresh.contains("--fork-session"), "fresh launch must not fork: \(fresh)")
    }

    func testForkInheritsAgentFlag() {
        // The fork inherits the source's --agent identity.
        let cmd = ClaudeTerminal.launchCommand(resumeID: nil, agent: "orc-backend", forkFromID: "src")
        XCTAssertTrue(cmd.contains("--agent"), "expected --agent in: \(cmd)")
        XCTAssertTrue(cmd.contains("orc-backend"), "expected agent name in: \(cmd)")
        XCTAssertTrue(cmd.contains("--fork-session"))
    }

    func testEffortFlagFollowsModel() {
        let cmd = ClaudeTerminal.launchCommand(resumeID: nil, agent: "orc-pr-reviewer", model: "opus", effort: "medium", forkFromID: nil)
        XCTAssertTrue(cmd.contains("--model"), "expected --model in: \(cmd)")
        XCTAssertTrue(cmd.contains("--effort"), "expected --effort in: \(cmd)")
        XCTAssertLessThan(cmd.range(of: "--model")!.lowerBound, cmd.range(of: "--effort")!.lowerBound)
        XCTAssertTrue(cmd.contains("medium"))
        let none = ClaudeTerminal.launchCommand(resumeID: nil, effort: "", forkFromID: nil)
        XCTAssertFalse(none.contains("--effort"))
    }

    func testInjectsOrchestratorMcpServerWithoutEnv() throws {
        // The MCP server rides on --mcp-config (no .mcp.json); the socket is
        // inherited from the shell, so the payload carries no env block.
        let json = ClaudeTerminal.mcpConfigJSON()
        let parsed = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        let server = (parsed?["mcpServers"] as? [String: Any])?["orchestrator"] as? [String: Any]
        XCTAssertEqual(server?["args"] as? [String], ["mcp"])
        XCTAssertNil(server?["env"], "socket must come from the inherited env: \(json)")

        let cmd = ClaudeTerminal.launchCommand(resumeID: nil, agent: "orc-pr-reviewer")
        XCTAssertTrue(cmd.contains("--mcp-config"), "expected --mcp-config in: \(cmd)")
        // --mcp-config is variadic: the next token must be a flag.
        let after = cmd.range(of: "--mcp-config")!.upperBound
        XCTAssertTrue(cmd[after...].contains(" '--agent'"), "a flag must follow the payload: \(cmd)")
    }
}
