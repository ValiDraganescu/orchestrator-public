import XCTest
@testable import OrchestratorCore

/// `ClaudeLaunchOptions`: the launch switches that used to be fixed (Code
/// Mode, channels, permission mode, Chrome), what they put on the command
/// line, how a terminal keeps them and how the popover remembers them.
final class ClaudeLaunchOptionsTests: XCTestCase {
    /// The flags every agent was launched with before these were options.
    private static let historicFlags = "'--dangerously-load-development-channels' 'server:orchestrator' '--dangerously-skip-permissions' '--chrome'"

    func testTheDefaultsLaunchExactlyAsBefore() {
        let cmd = ClaudeTerminal.launchCommand(resumeID: nil)
        XCTAssertTrue(cmd.hasPrefix("env CLAUDE_CODE_DISABLE_BG_EXIT_HANDOFF=1 'claude' " + Self.historicFlags + " "), cmd)
        XCTAssertFalse(cmd.contains("CODE_MODE"), cmd)
        XCTAssertFalse(cmd.contains("--permission-mode"), cmd)
        XCTAssertEqual(ClaudeTerminal.launchCommand(resumeID: "r", options: .standard), ClaudeTerminal.launchCommand(resumeID: "r"))
    }

    func testCodeModeSetsTheVariableAndDropsChrome() {
        let options = ClaudeLaunchOptions(codeMode: true)
        let cmd = ClaudeTerminal.launchCommand(resumeID: nil, configDir: "/p", options: options)
        XCTAssertTrue(cmd.hasPrefix("env CLAUDE_CODE_DISABLE_BG_EXIT_HANDOFF=1 CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1 CLAUDE_CONFIG_DIR='/p' 'claude' "), cmd)
        XCTAssertFalse(cmd.contains("--chrome"), "Code Mode can't use Claude in Chrome: \(cmd)")
        XCTAssertTrue(cmd.contains("'--dangerously-load-development-channels' 'server:orchestrator'"), cmd)
        XCTAssertFalse(options.usesChrome)
        // A resume keeps Code Mode: Claude Code refuses a Code Mode session without it.
        XCTAssertTrue(ClaudeTerminal.launchCommand(resumeID: "abc", options: options).contains("CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1"))
    }

    func testChannelsChromeAndPermissionModes() {
        let quiet = ClaudeTerminal.launchCommand(resumeID: nil, options: ClaudeLaunchOptions(channels: false, chrome: false))
        XCTAssertFalse(quiet.contains("development-channels"), quiet)
        XCTAssertFalse(quiet.contains("--chrome"), quiet)
        XCTAssertTrue(quiet.contains("'--dangerously-skip-permissions'"), quiet)
        XCTAssertTrue(quiet.contains("'--mcp-config'"), "the orchestrator MCP server stays: \(quiet)")

        for mode in ClaudePermissionMode.allCases where mode != .bypassPermissions {
            let cmd = ClaudeTerminal.launchCommand(resumeID: nil, options: ClaudeLaunchOptions(permissionMode: mode))
            XCTAssertTrue(cmd.contains("'--permission-mode' '\(mode.rawValue)'"), cmd)
            XCTAssertFalse(cmd.contains("--dangerously-skip-permissions"), cmd)
        }
    }

    /// The startup chain knows Claude is up by its footer, which names the
    /// mode (captured from Claude Code 2.1.325).
    func testEachModeHasItsOwnFooterNeedle() {
        let needles = ClaudePermissionMode.allCases.map(\.footerNeedle)
        XCTAssertEqual(Set(needles).count, needles.count)
        XCTAssertFalse(needles.contains { $0.contains(" ") }, "stripped output has no spaces")
    }

    func testDecodingFillsGapsWithTheDefaults() throws {
        let partial = try JSONDecoder().decode(ClaudeLaunchOptions.self, from: Data(#"{"codeMode":true,"permissionMode":"someFutureMode"}"#.utf8))
        XCTAssertEqual(partial, ClaudeLaunchOptions(codeMode: true))
        let empty = try JSONDecoder().decode(ClaudeLaunchOptions.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, .standard)
        let round = ClaudeLaunchOptions(codeMode: true, channels: false, permissionMode: .acceptEdits, chrome: false)
        XCTAssertEqual(try JSONDecoder().decode(ClaudeLaunchOptions.self, from: JSONEncoder().encode(round)), round)
    }

    @MainActor
    func testATerminalKeepsItsOptionsThroughPersistence() throws {
        let root = RootProject(cwd: "/tmp/p", customTitle: "p", defaultBranch: "main")
        let coded = TerminalSession(projectID: root.id, projectSocketPath: root.controlSocketPath, initialCwd: "/tmp/p", kind: .claude)
        coded.launchOptions = ClaudeLaunchOptions(codeMode: true, permissionMode: .auto)
        let plain = TerminalSession(projectID: root.id, projectSocketPath: root.controlSocketPath, initialCwd: "/tmp/p", kind: .claude)
        root.children = [coded, plain]
        let saved = TerminalStore.serializeRoot(root)
        XCTAssertEqual(saved.children[0].launchOptions, ClaudeLaunchOptions(codeMode: true, permissionMode: .auto))
        XCTAssertNil(saved.children[1].launchOptions, "standard options are not written")

        let decoded = try JSONDecoder().decode(PersistedRootV5.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(decoded.children[0].launchOptions?.codeMode, true)
        let legacy = try JSONDecoder().decode(PersistedSessionV5.self, from: Data(#"{"id":"\#(UUID().uuidString)","children":[]}"#.utf8))
        XCTAssertNil(legacy.launchOptions, "a state.json from before decodes as the standard options")
    }

    @MainActor
    func testThePopoverRemembersTheLastOptions() {
        let suite = "orc-launch-options-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ClaudeLaunchOptionsStore(defaults: defaults).options, .standard, "nothing picked yet: today's defaults")
        let store = ClaudeLaunchOptionsStore(defaults: defaults)
        store.options.codeMode = true
        store.options.permissionMode = .plan
        XCTAssertEqual(ClaudeLaunchOptionsStore(defaults: defaults).options, ClaudeLaunchOptions(codeMode: true, permissionMode: .plan))
    }
}
