import Foundation
import XCTest
import OrchestratorShared
@testable import OrchestratorCore

/// Grok Build agents: the launch command, the per-terminal agent file, how
/// a spawn starts (new / resume / fork), the channel block typed into the
/// prompt, `summary.json` titles, `auth.json` status, profile resolution,
/// hook payload normalization and the additive persistence fields.
final class GrokAgentsTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orc-grok-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    // MARK: Launch command

    func testLaunchCommandNewSession() {
        let cmd = GrokTerminal.launchCommand(grokPath: "/g/grok", start: .new("abc"), agentFile: "/a/x.md",
                                             model: "grok-4.7", effort: "high", rules: "be terse")
        XCTAssertEqual(cmd, "'/g/grok' '--trust' '--always-approve' '-s' 'abc' '--agent' '/a/x.md' '--model' 'grok-4.7' '--effort' 'high' '--rules' 'be terse'")
    }

    func testLaunchCommandResumeForkAndProfile() {
        let resume = GrokTerminal.launchCommand(grokPath: "grok", start: .resume("r1"), agentFile: "/a.md")
        XCTAssertTrue(resume.contains("'--resume' 'r1'"))
        XCTAssertFalse(resume.contains("'-s'"))
        let fork = GrokTerminal.launchCommand(grokPath: "grok", start: .fork(source: "src", newID: "new"), agentFile: "/a.md")
        XCTAssertTrue(fork.contains("'--resume' 'src' '--fork-session' '-s' 'new'"))
        let profiled = GrokTerminal.launchCommand(grokPath: "grok", start: .new("n"), agentFile: "/a.md",
                                                  grokHome: "/h/with space")
        XCTAssertTrue(profiled.hasPrefix("env GROK_HOME='/h/with space' 'grok'"))
        XCTAssertFalse(GrokTerminal.launchCommand(grokPath: "grok", start: .new("n"), agentFile: "/a.md").contains("GROK_HOME"))
    }

    /// The `env GROK_HOME=…` prefix must reach the process through a shell,
    /// the way the PTY runs it.
    func testGrokHomeReachesTheProcess() throws {
        let home = tmp.appendingPathComponent("with space").path
        let cmd = GrokTerminal.launchCommand(grokPath: "grok", start: .new("n"), agentFile: "/a.md", grokHome: home)
        let probe = cmd.replacingOccurrences(of: "'grok'", with: "sh -c 'printf %s \"$GROK_HOME\"' --")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-c", probe]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(String(decoding: data, as: UTF8.self), home)
    }

    // MARK: Start

    func testStartPicksNewResumeOrFork() {
        XCTAssertEqual(GrokTerminal.start(persistedID: nil, forkFrom: nil, grokHome: nil, exists: { _, _ in false }, mint: { "m" }), .new("m"))
        XCTAssertEqual(GrokTerminal.start(persistedID: "p", forkFrom: nil, grokHome: nil, exists: { _, _ in true }, mint: { "m" }), .resume("p"))
        // Persisted id whose session is gone (other profile): reuse it for a fresh session.
        XCTAssertEqual(GrokTerminal.start(persistedID: "p", forkFrom: nil, grokHome: nil, exists: { _, _ in false }, mint: { "m" }), .new("p"))
        XCTAssertEqual(GrokTerminal.start(persistedID: "p", forkFrom: "src", grokHome: nil, exists: { _, _ in true }, mint: { "m" }),
                       .fork(source: "src", newID: "m"))
    }

    func testSessionDirIsFoundUnderAnyCwdFolder() throws {
        let dir = tmp.appendingPathComponent("sessions/%2Fsome%2Fcwd/sid-1")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertEqual(GrokHome.sessionDir(grokHome: tmp.path, sessionID: "sid-1"), dir.path)
        XCTAssertNil(GrokHome.sessionDir(grokHome: tmp.path, sessionID: "missing"))
    }

    // MARK: Agent file + channel block

    func testAgentFileCarriesMCPListGuidanceAndPreset() {
        let content = GrokTerminal.agentFileContent(name: "orc-worker", description: "Builds \"things\"",
                                                    orcPath: "/Apps/O.app/orc", presetBody: "Do the task.")
        XCTAssertTrue(content.hasPrefix("---\nname: \"orc-worker\"\ndescription: \"Builds \\\"things\\\"\"\n"))
        // A YAML list: Grok rejects a map ("expected a sequence").
        XCTAssertTrue(content.contains("mcpServers:\n  - name: orchestrator\n    command: \"/Apps/O.app/orc\"\n    args: [\"mcp\"]\n    env:\n      ORCHESTRATOR_AGENT_ENGINE: \"grok\"\n---\n"))
        XCTAssertTrue(content.contains(GrokTerminal.channelGuidance))
        XCTAssertTrue(content.contains("\n\nDo the task.\n"))
    }

    func testWriteAgentFileUsesThePresetBody() throws {
        let project = tmp.appendingPathComponent("proj")
        let agents = project.appendingPathComponent(".claude/agents")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try "---\nname: reviewer\ndescription: Reviews code\n---\nReview carefully.\n"
            .write(to: agents.appendingPathComponent("reviewer.md"), atomically: true, encoding: .utf8)
        let id = UUID()
        let path = try GrokTerminal.writeAgentFile(terminalID: id, projectDir: project.path, preset: "reviewer")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let text = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertTrue(text.contains("name: \"reviewer\""))
        XCTAssertTrue(text.contains("description: \"Reviews code\""))
        XCTAssertTrue(text.contains("Review carefully."))
        XCTAssertFalse(text.contains("name: reviewer\ndescription"), "the preset's own frontmatter is stripped")
        XCTAssertTrue(path.hasSuffix("grok-agents/\(id.uuidString).md"))
    }

    func testChannelBlockMirrorsClaudesChannelTag() {
        let block = GrokTerminal.channelBlock(from: "pm:1a2b3c4d", type: "task", id: "m1", replyTo: nil, content: "Line 1\nLine 2")
        XCTAssertEqual(block, "<channel source=\"orchestrator\" from=\"pm:1a2b3c4d\" type=\"task\" id=\"m1\">\nLine 1\nLine 2\n</channel>")
        let reply = GrokTerminal.channelBlock(from: "a\"b", type: "result", id: "m2", replyTo: "m1", content: "ok")
        XCTAssertTrue(reply.hasPrefix("<channel source=\"orchestrator\" from=\"a'b\" type=\"result\" id=\"m2\" reply_to=\"m1\">"))
    }

    // MARK: summary.json titles

    func testManualTitleOnly() {
        XCTAssertEqual(GrokHome.manualTitle(summaryJSON: Data(#"{"generated_title":"my-title","title_is_manual":true}"#.utf8)), "my-title")
        XCTAssertNil(GrokHome.manualTitle(summaryJSON: Data(#"{"generated_title":"Auto title","title_is_manual":false}"#.utf8)))
        XCTAssertNil(GrokHome.manualTitle(summaryJSON: Data(#"{"session_summary":""}"#.utf8)))
        XCTAssertNil(GrokHome.manualTitle(summaryJSON: Data(#"{"generated_title":"  ","title_is_manual":true}"#.utf8)))
    }

    // MARK: auth.json

    func testAuthStatusParsing() {
        let logged = GrokAuthStatus.parse(Data(#"{"https://auth.x.ai::c":{"email":"a@b.c","refresh_token":"r","expires_at":"2026-11-01T00:00:00Z"}}"#.utf8))
        XCTAssertEqual(logged, GrokAuthStatus(loggedIn: true, email: "a@b.c", expiresAt: "2026-11-01T00:00:00Z"))
        XCTAssertFalse(GrokAuthStatus.parse(Data(#"{"x":{"email":"a@b.c"}}"#.utf8)).loggedIn)
        XCTAssertFalse(GrokAuthStatus.parse(Data("not json".utf8)).loggedIn)
        XCTAssertFalse(GrokAuthStatus.read(grokHome: tmp.path).loggedIn, "no auth.json = logged out")
    }

    // MARK: Profiles

    func testProfileChoicePersistsAndFollowsTheClaudeProfile() {
        for choice in [GrokProfileChoice.followClaude, .master, .profile(UUID())] {
            XCTAssertEqual(GrokProfileChoice(persisted: choice.persisted), choice)
        }
        XCTAssertEqual(GrokProfileChoice(persisted: "garbage"), .followClaude)

        let work = GrokProfile(name: "Work", slug: "work")
        let personal = GrokProfile(name: "Personal", slug: "me")
        let grok = [work, personal]
        XCTAssertNil(GrokProfileChoice.followClaude.resolve(claudeProfile: nil, grokProfiles: grok))
        // By slug, then by name.
        XCTAssertEqual(GrokProfileChoice.followClaude.resolve(claudeProfile: ClaudeProfile(name: "Job", slug: "work"), grokProfiles: grok), work)
        XCTAssertEqual(GrokProfileChoice.followClaude.resolve(claudeProfile: ClaudeProfile(name: "personal", slug: "personal"), grokProfiles: grok), personal)
        XCTAssertNil(GrokProfileChoice.followClaude.resolve(claudeProfile: ClaudeProfile(name: "Other", slug: "other"), grokProfiles: grok))
        XCTAssertNil(GrokProfileChoice.master.resolve(claudeProfile: ClaudeProfile(name: "Work", slug: "work"), grokProfiles: grok))
        XCTAssertEqual(GrokProfileChoice.profile(personal.id).resolve(claudeProfile: nil, grokProfiles: grok), personal)
    }

    func testProfileDirsLiveUnderGrokProfiles() {
        let p = GrokProfile(name: "Work", slug: "work")
        XCTAssertEqual(p.home, (NSHomeDirectory() as NSString).appendingPathComponent(".grok-profiles/work"))
        XCTAssertEqual(p.shellAlias, "alias grok-work='GROK_HOME=~/.grok-profiles/work grok'")
    }

    // MARK: Hook payloads

    func testHookPayloadReadsBothEngines() throws {
        let grok = try XCTUnwrap(HookPayload(data: Data(#"{"hookEventName":"stop","hook_event_name":"Stop","session_id":"s","lastAssistantMessage":"Done?","backgroundTasks":[{"type":"shell"}],"reason":"end_turn"}"#.utf8), environment: [:]))
        XCTAssertEqual(grok.engine, "grok")
        XCTAssertEqual(grok.eventName, "Stop")
        XCTAssertEqual(grok.string("last_assistant_message"), "Done?")
        XCTAssertEqual(grok.array("background_tasks")?.count, 1)
        XCTAssertFalse(grok.isQuitStop)

        let claude = try XCTUnwrap(HookPayload(data: Data(#"{"hook_event_name":"Stop","session_id":"s","last_assistant_message":"Hi"}"#.utf8), environment: [:]))
        XCTAssertEqual(claude.engine, "claude")
        XCTAssertEqual(claude.string("last_assistant_message"), "Hi")
        XCTAssertNil(claude.string("missing_key"))

        let env = try XCTUnwrap(HookPayload(data: Data(#"{"hook_event_name":"Stop"}"#.utf8), environment: ["GROK_HOOK_EVENT": "stop"]))
        XCTAssertEqual(env.engine, "grok")
        let quit = try XCTUnwrap(HookPayload(data: Data(#"{"hook_event_name":"Stop","reason":"shutdown"}"#.utf8), environment: [:]))
        XCTAssertTrue(quit.isQuitStop)
        XCTAssertNil(HookPayload(data: Data("[]".utf8), environment: [:]))
    }

    // MARK: Persistence (additive optionals)

    func testEngineAndGrokProfileAreAdditive() throws {
        let legacySession = #"{"id":"\#(UUID().uuidString)","children":[],"kind":"claude"}"#
        XCTAssertNil(try JSONDecoder().decode(PersistedSessionV5.self, from: Data(legacySession.utf8)).engine)
        let legacyRoot = #"{"id":"\#(UUID().uuidString)","cwd":"/tmp/p","children":[]}"#
        XCTAssertNil(try JSONDecoder().decode(PersistedRootV5.self, from: Data(legacyRoot.utf8)).grokProfile)

    }

    // MARK: Inbox gate

    @MainActor
    func testInboxTypesOnlyIntoAnIdleReadyPrompt() {
        let session = TerminalSession(projectID: UUID(), projectSocketPath: "/tmp/x.sock", initialCwd: "/tmp",
                                      kind: .claude, engine: .grok)
        let view = TerminalHostView(frame: .zero)
        XCTAssertFalse(TypedInbox.canType(session: session, view: view), "not running")
        session.setRunningForTesting(true)
        XCTAssertFalse(TypedInbox.canType(session: session, view: view), "prompt not ready")
        session.agentDidStart()
        XCTAssertTrue(TypedInbox.canType(session: session, view: view))
        session.activity = .working
        XCTAssertFalse(TypedInbox.canType(session: session, view: view), "mid-turn")
        session.activity = .finished
        XCTAssertTrue(TypedInbox.canType(session: session, view: view))
        view.lastUserKeystrokeAt = 100
        XCTAssertFalse(TypedInbox.canType(session: session, view: view, now: 101), "user typing")
        XCTAssertTrue(TypedInbox.canType(session: session, view: view, now: 100 + TypedInbox.userTypingGrace + 1))
    }
}
