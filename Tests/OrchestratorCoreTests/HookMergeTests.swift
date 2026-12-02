import XCTest
@testable import OrchestratorCore

/// Pure-function tests for `ClaudeTerminal.mergeOrchestratorHook` and its
/// signature recognizer. The transform is identity-keyed: it must collapse
/// every stale Orchestrator hook (any bundle path) into one current block
/// while never touching a user-authored hook. None of these tests write
/// files — they assert on the in-memory `[String: Any]` hooks dict and the
/// change flag returned by the transform.
final class HookMergeTests: XCTestCase {

    // MARK: - helpers

    /// Build a `{hooks:[{type:"command",command:cmd}]}` block.
    private func block(_ cmd: String) -> [String: Any] {
        ["hooks": [["type": "command", "command": cmd]]]
    }

    /// Extract the `command` strings from `hooks[event]`, in order.
    private func commands(_ hooks: [String: Any], _ event: String) -> [String] {
        guard let entries = hooks[event] as? [[String: Any]] else { return [] }
        return entries.flatMap { matcher -> [String] in
            (matcher["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
        }
    }

    private let currentSession = "'/Applications/Orchestrator.app/Contents/MacOS/orc' session \"$ORCHESTRATOR_SESSION_ID\""
    private let currentStop = "'/Applications/Orchestrator.app/Contents/MacOS/orc' agent-stop \"$ORCHESTRATOR_SESSION_ID\""
    private let staleStop = "/Applications/OrchestratorV2.app/Contents/MacOS/orc claude-stop \"$ORCHESTRATOR_SESSION_ID\""
    private let staleSession = "/Applications/OrchestratorV2.app/Contents/MacOS/orc claude-session \"$ORCHESTRATOR_SESSION_ID\""

    // MARK: - collapse stale + correct → one correct block

    func testStaleSessionStartCollapsesWithCorrectBlock() {
        var hooks: [String: Any] = [
            "SessionStart": [block(staleSession), block(currentSession)]
        ]
        let changed = ClaudeTerminal.mergeOrchestratorHook(&hooks, eventKey: "SessionStart", command: currentSession)
        XCTAssertTrue(changed)
        XCTAssertEqual(commands(hooks, "SessionStart"), [currentSession])
    }

    // MARK: - multiple stacked stale blocks collapse in one pass

    func testStackedStaleBlocksCollapseToOne() {
        let staleA = "/Applications/OrchestratorV2.app/Contents/MacOS/orc claude-stop \"$ORCHESTRATOR_SESSION_ID\""
        let staleB = "'/old/path/with space/orc' claude-stop \"$ORCHESTRATOR_SESSION_ID\""
        var hooks: [String: Any] = [
            "Stop": [block(staleA), block(staleB), block(currentStop)]
        ]
        let changed = ClaudeTerminal.mergeOrchestratorHook(&hooks, eventKey: "Stop", command: currentStop)
        XCTAssertTrue(changed)
        XCTAssertEqual(commands(hooks, "Stop"), [currentStop])
    }

    // MARK: - user hooks preserved verbatim, in position

    func testUserHookPreservedAndKeepsPosition() {
        let userCmd = "/usr/local/bin/my-notify --on-stop"
        var hooks: [String: Any] = [
            "Stop": [block(userCmd), block(staleStop)]
        ]
        let changed = ClaudeTerminal.mergeOrchestratorHook(&hooks, eventKey: "Stop", command: currentStop)
        XCTAssertTrue(changed)
        // user block first (unchanged), then exactly one fresh Orchestrator block
        XCTAssertEqual(commands(hooks, "Stop"), [userCmd, currentStop])
    }

    func testUserHookByteIdenticalWhenAlreadyIdempotent() {
        let userCmd = "echo hello"
        let original: [[String: Any]] = [block(userCmd), block(currentStop)]
        var hooks: [String: Any] = ["Stop": original]
        let changed = ClaudeTerminal.mergeOrchestratorHook(&hooks, eventKey: "Stop", command: currentStop)
        XCTAssertFalse(changed)
        XCTAssertEqual(commands(hooks, "Stop"), [userCmd, currentStop])
    }

    // MARK: - path-existence is never the discriminator

    func testUserHookWithNonExistentPathIsPreserved() {
        // A user hook whose binary does not resolve on disk — must survive,
        // because removal is decided by command signature, not by stat().
        let userCmd = "/nonexistent/path/to/some-tool --flag"
        var hooks: [String: Any] = [
            "SessionStart": [block(userCmd), block(staleSession)]
        ]
        let changed = ClaudeTerminal.mergeOrchestratorHook(&hooks, eventKey: "SessionStart", command: currentSession)
        XCTAssertTrue(changed)
        XCTAssertEqual(commands(hooks, "SessionStart"), [userCmd, currentSession])
    }

    // MARK: - other event keys untouched

    func testOtherEventKeysAreNotReadOrWritten() {
        let preTool: [[String: Any]] = [block("/some/tool pre")]
        let postTool: [[String: Any]] = [block("orc claude-stop \"$X\"")] // looks like ours but under a foreign event
        var hooks: [String: Any] = [
            "PreToolUse": preTool,
            "PostToolUse": postTool,
            "UserPromptSubmit": [block("notify-prompt")],
        ]
        _ = ClaudeTerminal.mergeOrchestratorHook(&hooks, eventKey: "Stop", command: currentStop)
        XCTAssertEqual(commands(hooks, "PreToolUse"), ["/some/tool pre"])
        XCTAssertEqual(commands(hooks, "PostToolUse"), ["orc claude-stop \"$X\""])
        XCTAssertEqual(commands(hooks, "UserPromptSubmit"), ["notify-prompt"])
    }

    // MARK: - idempotence via the change flag

    func testCorrectSingleBlockYieldsNoChange() {
        var hooks: [String: Any] = ["Stop": [block(currentStop)]]
        let changed = ClaudeTerminal.mergeOrchestratorHook(&hooks, eventKey: "Stop", command: currentStop)
        XCTAssertFalse(changed)
        XCTAssertEqual(commands(hooks, "Stop"), [currentStop])
    }

    // MARK: - from-scratch path

    func testEmptyHooksGetsExactlyOneBlock() {
        var hooks: [String: Any] = [:]
        let s = ClaudeTerminal.mergeOrchestratorHook(&hooks, eventKey: "SessionStart", command: currentSession)
        let t = ClaudeTerminal.mergeOrchestratorHook(&hooks, eventKey: "Stop", command: currentStop)
        XCTAssertTrue(s)
        XCTAssertTrue(t)
        XCTAssertEqual(commands(hooks, "SessionStart"), [currentSession])
        XCTAssertEqual(commands(hooks, "Stop"), [currentStop])
    }

    func testMissingEventArrayGetsOneBlock() {
        var hooks: [String: Any] = ["PreToolUse": [block("foo")]]
        let changed = ClaudeTerminal.mergeOrchestratorHook(&hooks, eventKey: "Stop", command: currentStop)
        XCTAssertTrue(changed)
        XCTAssertEqual(commands(hooks, "Stop"), [currentStop])
        XCTAssertEqual(commands(hooks, "PreToolUse"), ["foo"]) // untouched
    }

    // MARK: - recognition keys on the signature, not the bundle path

    func testThirdBundlePathIsRecognizedAndCollapsed() {
        let thirdPath = "/Users/someone/Builds/OrchestratorNightly.app/Contents/MacOS/orc claude-stop \"$ORCHESTRATOR_SESSION_ID\""
        var hooks: [String: Any] = [
            "Stop": [block(thirdPath), block(currentStop)]
        ]
        let changed = ClaudeTerminal.mergeOrchestratorHook(&hooks, eventKey: "Stop", command: currentStop)
        XCTAssertTrue(changed)
        XCTAssertEqual(commands(hooks, "Stop"), [currentStop])
    }

    // MARK: - signature recognizer unit checks

    /// Pre-rename blocks (`claude-session` / `claude-stop` / `claude-state`)
    /// are still recognized so the next merge prunes them from a project's
    /// settings instead of leaving hooks that call removed commands.
    func testPreRenameBlocksArePrunedOnMerge() {
        var hooks: [String: Any] = [
            "SessionStart": [block("'/A/orc' claude-session \"$X\"")],
            "Stop": [block("'/A/orc' claude-stop \"$X\""), block("'/A/orc' claude-state \"$X\"")],
        ]
        _ = ClaudeTerminal.mergeOrchestratorHook(&hooks, eventKey: "SessionStart", command: currentSession)
        _ = ClaudeTerminal.mergeOrchestratorHook(&hooks, eventKey: "Stop", command: currentStop)
        _ = ClaudeTerminal.mergeStateHook(&hooks, eventKey: "Stop", matcher: nil, command: "'/A/orc' agent-state \"$X\"")
        XCTAssertEqual(commands(hooks, "SessionStart"), [currentSession])
        XCTAssertEqual(commands(hooks, "Stop").sorted(), [currentStop, "'/A/orc' agent-state \"$X\""].sorted())
    }

    func testRecognizerAcceptsQuotedAndUnquotedOrcPaths() {
        XCTAssertTrue(ClaudeTerminal.isOrchestratorHookCommand(currentStop))
        XCTAssertTrue(ClaudeTerminal.isOrchestratorHookCommand(staleSession))
        XCTAssertTrue(ClaudeTerminal.isOrchestratorHookCommand("orc claude-session \"$X\""))
    }

    func testRecognizerRejectsNonOrchestratorCommands() {
        XCTAssertFalse(ClaudeTerminal.isOrchestratorHookCommand(nil))
        XCTAssertFalse(ClaudeTerminal.isOrchestratorHookCommand(""))
        // basename not `orc`
        XCTAssertFalse(ClaudeTerminal.isOrchestratorHookCommand("/usr/bin/orca claude-stop \"$X\""))
        // right binary, wrong subcommand
        XCTAssertFalse(ClaudeTerminal.isOrchestratorHookCommand("/path/orc mcp"))
        // only one token
        XCTAssertFalse(ClaudeTerminal.isOrchestratorHookCommand("/path/orc"))
    }

    // MARK: - Bash denylist PreToolUse merge

    private let denylistScript = "/Users/x/Library/Application Support/Orchestrator/hooks/block-dangerous-bash.sh"

    func testDenylistMergeInsertsBlockFromScratch() {
        var hooks: [String: Any] = [:]
        let changed = ClaudeTerminal.mergeDenylistHook(&hooks, scriptPath: denylistScript)
        XCTAssertTrue(changed)
        let entries = hooks["PreToolUse"] as? [[String: Any]]
        XCTAssertEqual(entries?.count, 1)
        XCTAssertEqual(entries?.first?["matcher"] as? String, "Bash")
        let inner = entries?.first?["hooks"] as? [[String: Any]]
        XCTAssertEqual(inner?.first?["command"] as? String,
                       "'\(denylistScript)'")
        XCTAssertEqual(inner?.first?["timeout"] as? Int, 10)
    }

    func testDenylistMergeIsIdempotent() {
        var hooks: [String: Any] = [:]
        _ = ClaudeTerminal.mergeDenylistHook(&hooks, scriptPath: denylistScript)
        let changed = ClaudeTerminal.mergeDenylistHook(&hooks, scriptPath: denylistScript)
        XCTAssertFalse(changed)
        XCTAssertEqual((hooks["PreToolUse"] as? [[String: Any]])?.count, 1)
    }

    func testDenylistMergeCollapsesStaleInstallPath() {
        let stale: [String: Any] = [
            "matcher": "Bash",
            "hooks": [["type": "command",
                       "command": "'/old/path/hooks/block-dangerous-bash.sh'"]],
        ]
        var hooks: [String: Any] = ["PreToolUse": [stale]]
        let changed = ClaudeTerminal.mergeDenylistHook(&hooks, scriptPath: denylistScript)
        XCTAssertTrue(changed)
        let entries = hooks["PreToolUse"] as? [[String: Any]]
        XCTAssertEqual(entries?.count, 1)
        let inner = entries?.first?["hooks"] as? [[String: Any]]
        XCTAssertEqual(inner?.first?["command"] as? String, "'\(denylistScript)'")
    }

    func testDenylistMergePreservesUserPreToolUseBlocks() {
        let userBlock: [String: Any] = [
            "matcher": "Bash",
            "hooks": [["type": "command", "command": "/usr/local/bin/my-linter --check"]],
        ]
        var hooks: [String: Any] = ["PreToolUse": [userBlock]]
        let changed = ClaudeTerminal.mergeDenylistHook(&hooks, scriptPath: denylistScript)
        XCTAssertTrue(changed)
        XCTAssertEqual(commands(hooks, "PreToolUse"),
                       ["/usr/local/bin/my-linter --check", "'\(denylistScript)'"])
    }

    func testDenylistMergeLeavesOtherEventsUntouched() {
        var hooks: [String: Any] = ["Stop": [block(currentStop)]]
        _ = ClaudeTerminal.mergeDenylistHook(&hooks, scriptPath: denylistScript)
        XCTAssertEqual(commands(hooks, "Stop"), [currentStop])
    }

    func testDenylistRecognizerRejectsOtherScripts() {
        XCTAssertFalse(ClaudeTerminal.isDenylistHookBlock(
            ["hooks": [["type": "command", "command": "/path/other-script.sh"]]]))
        XCTAssertFalse(ClaudeTerminal.isDenylistHookBlock([:]))
    }
}
