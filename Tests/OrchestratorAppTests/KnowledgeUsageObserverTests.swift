import OrchestratorCore
@testable import OrchestratorProjectDocs
import XCTest
@testable import Orchestrator

/// Knowledge base analytics, the app side: from an `AgentStateEvent` (what the PostToolUse
/// hook relays) through `KnowledgeUsageObserver` to a stored row, the launch's `index`
/// event, and what the observer costs on main.
@MainActor
final class KnowledgeUsageObserverTests: XCTestCase {
    private var root: URL!
    private var docs: URL!
    private var database: KnowledgeUsageDatabase!
    private var recorder: KnowledgeUsageRecorder!
    private var observer: KnowledgeUsageObserver!
    private var agent: TerminalSession!
    private var lookups = 0
    private let project = UUID()

    override func setUp() async throws {
        // realpath, so the folder is named as the classifier resolves it.
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("orc-kb-observer-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: try XCTUnwrap(realpath(base.path, nil).map { pointer -> String in
            defer { free(pointer) }
            return String(cString: pointer)
        }), isDirectory: true)
        docs = root.appendingPathComponent("project-docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs.appendingPathComponent("knowledge"), withIntermediateDirectories: true)
        try "---\nsummary: S.\narea: dev\n---\n# X\n".write(to: docs.appendingPathComponent("knowledge/x.md"), atomically: true, encoding: .utf8)
        try "# Knowledge base\n\n## dev\n\n- [X](x.md): S.\n- [Y](y.md): T.\n".write(to: docs.appendingPathComponent("knowledge/INDEX.md"), atomically: true, encoding: .utf8)
        try "gitdir: elsewhere\n".write(to: docs.appendingPathComponent(".git"), atomically: true, encoding: .utf8)

        AgentDocsFolders.useStorage(root.appendingPathComponent("ready-folders.json"))
        AgentDocsFolders.set(projectID: project, path: docs.path)
        database = try KnowledgeUsageDatabase(url: root.appendingPathComponent("kb-analytics.sqlite"))
        recorder = KnowledgeUsageRecorder(database: database)
        agent = TerminalSession(projectID: project, projectSocketPath: "/tmp/x.sock", initialCwd: root.path,
                                customTitle: "worker", kind: .claude)
        lookups = 0
        observer = KnowledgeUsageObserver(usage: recorder) { [unowned self] id in
            self.lookups += 1
            return id == self.agent.id ? self.agent : nil
        }
    }

    override func tearDown() async throws {
        AgentDocsFolders.onLaunch(nil)
        AgentDocsFolders.useStorage(nil)
        if let root { try? FileManager.default.removeItem(at: root) }
        (root, docs, database, recorder, observer, agent) = (nil, nil, nil, nil, nil, nil)
    }

    private func post(_ tool: String, path: String? = nil, pattern: String? = nil, command: String? = nil, cwd: String? = nil,
                      session: UUID? = nil) {
        observer.toolUsed(project: project, session: session ?? agent.id,
                          event: AgentStateEvent(hookEvent: "PostToolUse", toolName: tool, filePath: path, pattern: pattern,
                                                 command: command, cwd: cwd))
    }

    // MARK: Tool calls → rows

    func testFileToolsOnAKnowledgeDocumentEndAsTheRightEvent() async throws {
        let knowledge = docs.appendingPathComponent("knowledge").path
        post("Read", path: knowledge + "/x.md")
        post("Edit", path: knowledge + "/x.md")
        post("Write", path: knowledge + "/new.md")
        post("Grep", path: knowledge, pattern: "retry limits")
        post("Read", path: knowledge + "/INDEX.md")
        await recorder.flush()

        let events = try database.events(project: project, since: nil)
        XCTAssertEqual(events.map(\.kind), [.open, .write, .write, .search, .open])
        XCTAssertEqual(events.map(\.slug), ["x", "x", "new", nil, "INDEX"])
        XCTAssertEqual(events[3].query, "retry limits")
        XCTAssertNil(events[3].hitCount, "a file search has no hit count")
        XCTAssertTrue(events.allSatisfy { $0.source == .file && $0.session == agent.id && $0.agent == "worker" && $0.project == project })

        let rows = try database.agents(project: project, since: nil)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].toolCalls, 5)
        XCTAssertEqual(rows[0].codeEdits, 0, "an edit in the docs folder is not a code edit")
    }

    func testAnEditOutsideTheDocsFolderIsACodeEditOnTheAgentsRow() async throws {
        post("Edit", path: root.appendingPathComponent("Sources/App.swift").path)
        post("Write", path: root.appendingPathComponent("Sources/New.swift").path)
        post("Read", path: root.appendingPathComponent("Sources/App.swift").path)
        await recorder.flush()

        XCTAssertEqual(try database.events(project: project, since: nil), [], "no path of the code is stored")
        let rows = try database.agents(project: project, since: nil)
        XCTAssertEqual(rows.map(\.agent), ["worker"])
        XCTAssertEqual(rows[0].codeEdits, 2)
        XCTAssertEqual(rows[0].toolCalls, 3)
        XCTAssertNotNil(rows[0].firstCodeEditAt)
    }

    /// What an `orc` that relays no path sends (an older build's hook, which a Lab agent in
    /// a project of the daily driver runs): the call counts, the edit is not a code edit.
    func testAnEditWhoseHookRelayedNoPathIsNotACodeEdit() async throws {
        post("Edit")
        post("Write")
        post("Read")
        await recorder.flush()

        XCTAssertEqual(try database.events(project: project, since: nil), [])
        let rows = try database.agents(project: project, since: nil)
        XCTAssertEqual(rows.map(\.toolCalls), [3])
        XCTAssertEqual(rows.map(\.codeEdits), [0], "it could have been a knowledge document")
        XCTAssertNil(rows[0].firstCodeEditAt)
    }

    func testABashCommandStoresOnlyWhatItReadsInTheKnowledgeFolder() async throws {
        post("Bash")                                                   // `ls -la`: the hook relayed no command
        post("Bash", command: "cat \(docs.path)/knowledge/x.md", cwd: root.path)
        post("Bash", command: "cat knowledge/x.md | head", cwd: docs.path)
        await recorder.flush()

        let events = try database.events(project: project, since: nil)
        XCTAssertEqual(events.map(\.kind), [.open, .open])
        XCTAssertEqual(events.map(\.slug), ["x", "x"])
        XCTAssertTrue(events.allSatisfy { $0.source == .shell })
        let rows = try database.agents(project: project, since: nil)
        XCTAssertEqual(rows[0].toolCalls, 3, "every Bash call still counts as a tool call")
        XCTAssertEqual(rows[0].codeEdits, 0)
    }

    func testAProjectWithoutDocsStillCountsCodeEdits() async throws {
        AgentDocsFolders.set(projectID: project, path: nil)
        post("Read", path: docs.path + "/knowledge/x.md")
        post("Edit", path: root.path + "/Sources/App.swift")
        await recorder.flush()
        XCTAssertEqual(try database.events(project: project, since: nil), [])
        XCTAssertEqual(try database.agents(project: project, since: nil).first?.codeEdits, 1)
    }

    func testTheNameIsTheTerminalsCurrentOneAndItIsLookedUpOnce() async throws {
        let knowledge = docs.appendingPathComponent("knowledge").path
        post("Read", path: knowledge + "/x.md")
        agent.customTitle = "worker renamed"
        post("Read", path: knowledge + "/x.md")
        post("Read", path: knowledge + "/x.md", session: UUID())   // a terminal that is gone
        await recorder.flush()
        let events = try database.events(project: project, since: nil)
        XCTAssertEqual(events.map(\.agent), ["worker", "worker renamed", ""])
        XCTAssertEqual(lookups, 2, "the tree is walked once per terminal, not once per tool call")
    }

    // MARK: The launch index

    func testALaunchThatCarriedTheIndexStoresOneIndexEvent() async throws {
        let launched = expectation(description: "launch observer")
        var seen: AgentDocsFolders.Launch?
        AgentDocsFolders.onLaunch { launch in
            Task { @MainActor in
                seen = launch
                launched.fulfill()
            }
        }
        // What `Session.scheduleClaudeStartup` does, in one statement on main.
        let command = ClaudeTerminal.launchCommand(
            resumeID: nil, projectDir: root.path, agent: nil, model: nil, configDir: nil,
            docsFolder: AgentDocsFolders.launchFolder(projectID: project, session: agent.id))
        XCTAssertTrue(command.contains("Knowledge base index"))
        await fulfillment(of: [launched], timeout: 5)
        observer.launched(try XCTUnwrap(seen))

        let events = try await indexEvents(count: 1)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].source, .launch)
        XCTAssertEqual(events[0].hitCount, 2, "the documents the index lists")
        XCTAssertEqual(events[0].session, agent.id)
        XCTAssertEqual(events[0].agent, "worker")
        XCTAssertNil(events[0].slug)
        XCTAssertEqual(try database.agents(project: project, since: nil), [], "a launch is not a tool call")
    }

    func testALaunchWithoutAnIndexOrWithoutATerminalStoresNothing() async throws {
        // No documents listed.
        try "# Knowledge base\n".write(to: docs.appendingPathComponent("knowledge/INDEX.md"), atomically: true, encoding: .utf8)
        _ = AgentDocsPrompt.block(docsFolder: docs.path)
        observer.launched(AgentDocsFolders.Launch(project: project, session: agent.id, folder: docs.path))
        // No index file.
        try FileManager.default.removeItem(at: docs.appendingPathComponent("knowledge/INDEX.md"))
        _ = AgentDocsPrompt.block(docsFolder: docs.path)
        observer.launched(AgentDocsFolders.Launch(project: project, session: agent.id, folder: docs.path))
        // The launch got no docs folder, or names no terminal.
        observer.launched(AgentDocsFolders.Launch(project: project, session: agent.id, folder: nil))
        observer.launched(AgentDocsFolders.Launch(project: project, session: nil, folder: docs.path))
        let events = try await indexEvents(count: 1, wait: 0.5)
        XCTAssertEqual(events, [])
    }

    /// The index event is counted off main, then enqueued: wait for it.
    private func indexEvents(count: Int, wait: TimeInterval = 5) async throws -> [KnowledgeUsageEvent] {
        let deadline = Date().addingTimeInterval(wait)
        var events: [KnowledgeUsageEvent] = []
        repeat {
            await recorder.flush()
            events = try database.events(project: project, since: nil).filter { $0.kind == .index }
            if events.count >= count { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        } while Date() < deadline
        return events
    }

    // MARK: Quit

    func testFlushBeforeQuitStoresWhatIsPendingAndGivesUpOnABlockedDatabase() async throws {
        post("Read", path: docs.path + "/knowledge/x.md")
        KnowledgeUsageObserver.flushBeforeQuit(recorder)
        XCTAssertEqual(try database.events(project: project, since: nil).count, 1)

        let slow = DispatchQueue(label: "kb-analytics.stuck")
        let release = DispatchSemaphore(value: 0)
        slow.async { release.wait() }
        let stuck = KnowledgeUsageRecorder(database: database, interval: 5, queue: slow)
        let start = Date()
        KnowledgeUsageObserver.flushBeforeQuit(stuck, timeout: 0.2)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2, "quit is never held past the timeout")
        release.signal()
    }

    // MARK: Performance (contract.md → Performance; decisions.md D10)

    /// The observer runs on main once per tool call of every agent. 10,000 calls, with the
    /// recorder's queue blocked, must take under 200 ms in total: 20 µs each.
    func testTenThousandObservedToolCallsTakeUnder200msOnMain() async throws {
        let blocked = DispatchQueue(label: "kb-analytics.blocked")
        let release = DispatchSemaphore(value: 0)
        blocked.async { release.wait() }
        let recorder = KnowledgeUsageRecorder(database: database, interval: 5, queue: blocked)
        let observer = KnowledgeUsageObserver(usage: recorder) { [unowned self] id in id == self.agent.id ? self.agent : nil }
        let knowledge = docs.path + "/knowledge/x.md", code = root.path + "/Sources/App.swift"
        let events: [AgentStateEvent] = (0..<10_000).map { i in
            switch i % 4 {
            case 0: return AgentStateEvent(hookEvent: "PostToolUse", toolName: "Read", filePath: knowledge)
            case 1: return AgentStateEvent(hookEvent: "PostToolUse", toolName: "Edit", filePath: code)
            case 2: return AgentStateEvent(hookEvent: "PostToolUse", toolName: "Bash", command: "cat knowledge/x.md", cwd: docs.path)
            default: return AgentStateEvent(hookEvent: "PostToolUse", toolName: "Task")
            }
        }
        observer.toolUsed(project: project, session: agent.id, event: events[0])   // the one tree walk

        // This thread's CPU time, not the wall clock: the bound is on the work the observer
        // does on main, and the wall clock also counts the time other processes held the core
        // (400 to 900 ms when the suite runs beside 48 other test processes, 34 ms alone).
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        for event in events { observer.toolUsed(project: project, session: agent.id, event: event) }
        let ms = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000_000
        print("kb.usage.observe: 10,000 calls in \(String(format: "%.1f", ms)) ms (\(String(format: "%.2f", ms / 10)) µs each)")
        XCTAssertLessThan(ms, 200, "the observer took \(ms / 10) µs per tool call on main")

        release.signal()
        await recorder.flush()
        XCTAssertEqual(database.writeTransactions, 1, "10,001 tool calls are one transaction")
        XCTAssertEqual(try database.agents(project: project, since: nil).first?.toolCalls, 10_001)
    }
}
