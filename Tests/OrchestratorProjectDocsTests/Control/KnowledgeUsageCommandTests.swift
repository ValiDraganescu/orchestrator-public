import XCTest
import OrchestratorCore
import OrchestratorShared
@testable import OrchestratorProjectDocs

/// `docs_kb_usage`: the contract's JSON over a seeded database. The command itself runs with
/// a fixed `now`; the last tests go through the handlers over a real docs checkout.
@MainActor
final class KnowledgeUsageCommandTests: XCTestCase {
    private let project = UUID()
    private let other = UUID()
    private let worker = UUID(), builder = UUID(), reader = UUID()
    /// One hour after the seeded events.
    private let now = usageDate(3600)

    private func docs() -> DocsFixture {
        let f = DocsFixture(self)
        f.put("knowledge/a.md", knowledgeText("Alpha", area: "deploy"))
        f.put("knowledge/b.md", knowledgeText("Beta"))
        f.put("knowledge/c.md", knowledgeText("Gamma"))
        f.put("knowledge/INDEX.md", "# Index")
        return f
    }

    private func event(_ kind: KnowledgeUsageEvent.Kind, _ session: UUID, _ agent: String, at: Date, project: UUID? = nil,
                       source: KnowledgeUsageEvent.Source = .tool, slug: String? = nil, query: String? = nil,
                       hits: [String] = [], hitCount: Int? = nil) -> KnowledgeUsageEvent {
        KnowledgeUsageEvent(at: at, project: project ?? self.project, session: session, agent: agent, kind: kind, source: source,
                            slug: slug, query: query, hits: hits, hitCount: hitCount)
    }

    /// Three agents of the project and one of another project. `base(n)` is the time of step n.
    private func seed(_ db: KnowledgeUsageDatabase, base: (TimeInterval) -> Date = usageDate) throws {
        // "tests": launched with the index, searched, opened a, then edited code, wrote b.
        try db.record(event(.index, worker, "tests", at: base(0), source: .launch, hitCount: 3))
        try db.record(event(.search, worker, "tests", at: base(10), query: "retry limits", hits: ["a"], hitCount: 1))
        try db.record(event(.open, worker, "tests", at: base(20), slug: "a"))
        try db.noteToolCall(project: project, session: worker, agent: "tests", at: base(30), isCodeEdit: true)
        try db.noteToolCall(project: project, session: worker, agent: "tests", at: base(35), isCodeEdit: true)
        try db.record(event(.write, worker, "tests", at: base(40), source: .file, slug: "b"))
        // "Builder": edited code first, then searched (nothing found) and opened a.
        try db.noteToolCall(project: project, session: builder, agent: "Builder", at: base(50), isCodeEdit: true)
        try db.record(event(.search, builder, "Builder", at: base(55), query: "nothing", hitCount: 0))
        try db.record(event(.open, builder, "Builder", at: base(60), source: .shell, slug: "a"))
        // "reader": opened the index, never edited code.
        try db.noteToolCall(project: project, session: reader, agent: "reader", at: base(70), isCodeEdit: false)
        try db.record(event(.open, reader, "reader", at: base(70), source: .file, slug: "INDEX"))
        // Another project.
        let spy = UUID()
        try db.noteToolCall(project: other, session: spy, agent: "spy", at: base(80), isCodeEdit: true)
        try db.record(event(.open, spy, "spy", at: base(80), project: other, slug: "c"))
        try db.record(event(.search, spy, "spy", at: base(81), project: other, query: "secret", hitCount: 0))
    }

    private func seeded() throws -> (DocsFixture, KnowledgeUsageRecorder) {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        try seed(db)
        return (docs(), KnowledgeUsageRecorder(database: db))
    }

    private func run(_ args: [String: Any] = [:], _ f: DocsFixture, _ usage: KnowledgeUsageRecorder?,
                     project: UUID? = nil) async throws -> [String: Any] {
        var wire: [String: AnyCodable] = [:]
        for (key, value) in args { wire[key] = AnyCodable(value) }
        return try await KnowledgeUsageCommand.run(wire, f.docs, project: project ?? self.project, usage: usage, now: now)
    }

    private func refusal(_ args: [String: Any], _ f: DocsFixture, _ usage: KnowledgeUsageRecorder?) async -> String {
        do {
            _ = try await run(args, f, usage)
            XCTFail("docs_kb_usage should have been refused")
            return ""
        } catch let error as CommandError {
            return error.message
        } catch {
            XCTFail("unexpected \(error)")
            return ""
        }
    }

    private func agents(_ out: [String: Any]) -> [[String: Any]] { out["agents"] as? [[String: Any]] ?? [] }

    // MARK: The JSON

    func testTheContractsJSONForASeededDatabase() async throws {
        let (f, usage) = try seeded()
        let out = try await run([:], f, usage)

        let expected: [String: Any] = [
            "period_days": 30,
            "totals": ["searches": 2, "empty_searches": 1, "opens": 3, "writes": 1,
                       "agents_that_edited_code": 2, "agents_that_read_first": 1, "agents_started_with_index": 1],
            "agents": [
                ["session": reader.uuidString, "agent": "reader", "searches": 0, "opens": 1, "writes": 0, "code_edits": 0,
                 "started_with_index": false, "opened": ["INDEX"], "queries": [String](), "last_seen": "2027-01-15T08:01:10Z"],
                ["session": builder.uuidString, "agent": "Builder", "searches": 1, "opens": 1, "writes": 0, "code_edits": 1,
                 "read_before_first_edit": false, "started_with_index": false, "opened": ["a"], "queries": ["nothing"],
                 "last_seen": "2027-01-15T08:01:00Z"],
                ["session": worker.uuidString, "agent": "tests", "searches": 1, "opens": 1, "writes": 1, "code_edits": 2,
                 "read_before_first_edit": true, "started_with_index": true, "opened": ["a"], "queries": ["retry limits"],
                 "last_seen": "2027-01-15T08:00:40Z"],
            ],
            "documents": [["slug": "a", "opens": 2, "agents": 2, "last_opened": "2027-01-15T08:01:00Z"]],
            "never_opened": ["b", "c"],
            "nudges": [[String: Any]](),
        ]
        XCTAssertEqual(out as NSDictionary, expected as NSDictionary)

        // Exactly the contract's keys (plus the homework check's nudges), and real JSON booleans.
        XCTAssertEqual(Set(out.keys), ["period_days", "totals", "agents", "documents", "never_opened", "nudges"])
        let rows = agents(out)
        XCTAssertNil(rows[0]["read_before_first_edit"], "left out for an agent that never edited code")
        XCTAssertEqual(Set(rows[2].keys), ["session", "agent", "searches", "opens", "writes", "code_edits", "read_before_first_edit",
                                           "started_with_index", "opened", "queries", "last_seen"])
        let json = String(decoding: try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]), as: UTF8.self)
        XCTAssertTrue(json.contains(#""read_before_first_edit":true"#), json)
        XCTAssertTrue(json.contains(#""started_with_index":true"#), json)
        XCTAssertTrue(json.contains(#""started_with_index":false"#), json)
        XCTAssertTrue(json.contains(#""agents_started_with_index":1"#), json)
    }

    func testAnotherProjectsRowsAreNeverReturned() async throws {
        let (f, usage) = try seeded()
        let out = try await run([:], f, usage)
        let json = String(decoding: try JSONSerialization.data(withJSONObject: out), as: UTF8.self)
        XCTAssertFalse(json.contains("spy"), json)
        XCTAssertFalse(json.contains("secret"), json)
        XCTAssertEqual(out["never_opened"] as? [String], ["b", "c"], "c was opened only in the other project")

        let theirs = try await run([:], f, usage, project: other)
        XCTAssertEqual(agents(theirs).map { $0["agent"] as? String }, ["spy"])
        XCTAssertEqual((theirs["totals"] as? [String: Int])?["opens"], 1)
        let message = await refusal(["session": "spy"], f, usage)
        XCTAssertTrue(message.contains("no agent spy"), message)
    }

    func testADocumentDeletedSinceIsNotNeverOpened() async throws {
        let (f, usage) = try seeded()
        try FileManager.default.removeItem(at: f.docs.appendingPathComponent("knowledge/b.md"))   // written in the period, gone since
        let out = try await run([:], f, usage)
        XCTAssertEqual(out["never_opened"] as? [String], ["c"])
        let rows = out["documents"] as? [[String: Any]] ?? []
        XCTAssertEqual(rows.map { $0["slug"] as? String }, ["a"])
        XCTAssertNil(rows.first?["deleted"], "a document that exists carries no `deleted`")
    }

    func testAnOpenedDocumentDeletedSinceSaysDeleted() async throws {
        let (f, usage) = try seeded()
        try FileManager.default.removeItem(at: f.docs.appendingPathComponent("knowledge/a.md"))   // opened in the period, gone since
        let out = try await run([:], f, usage)
        let rows = out["documents"] as? [[String: Any]] ?? []
        XCTAssertEqual(rows.map { $0["slug"] as? String }, ["a"], "it keeps its row")
        XCTAssertEqual(rows.first?["deleted"] as? Bool, true)
        XCTAssertEqual(rows.first?["opens"] as? Int, 2)
        XCTAssertEqual(out["never_opened"] as? [String], ["b", "c"])
    }

    // MARK: days

    func testDaysDefaultsTo30AndIsHeldBetween1And365() async throws {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        try seed(db)
        // Three days before the rest.
        let old = UUID()
        try db.noteToolCall(project: project, session: old, agent: "old", at: usageDate(-3 * 86400), isCodeEdit: false)
        try db.record(event(.open, old, "old", at: usageDate(-3 * 86400), slug: "c"))
        let f = docs(), usage = KnowledgeUsageRecorder(database: db)

        func result(_ days: Any?) async throws -> (days: Int?, agents: [String]) {
            let out = try await run(days.map { ["days": $0] } ?? [:], f, usage)
            return (out["period_days"] as? Int, agents(out).compactMap { $0["agent"] as? String })
        }
        let byDefault = try await result(nil)
        XCTAssertEqual(byDefault.days, 30)
        XCTAssertEqual(byDefault.agents, ["reader", "Builder", "tests", "old"])

        let today = try await result(1)
        XCTAssertEqual(today.days, 1)
        XCTAssertEqual(today.agents, ["reader", "Builder", "tests"])

        let week = try await result(7.0)
        XCTAssertEqual(week.days, 7)
        XCTAssertEqual(week.agents.count, 4)

        let (zero, negative, huge) = (try await result(0), try await result(-5), try await result(100_000))
        XCTAssertEqual(zero.days, 1)
        XCTAssertEqual(negative.days, 1)
        XCTAssertEqual(huge.days, 365)
        XCTAssertEqual(huge.agents.count, 4)
    }

    // MARK: session

    func testSessionByUUIDAndByName() async throws {
        let (f, usage) = try seeded()
        let all = try await run([:], f, usage)

        for wanted in [builder.uuidString, builder.uuidString.lowercased(), "Builder", "BUILDER", "  builder "] {
            let out = try await run(["session": wanted], f, usage)
            XCTAssertEqual(agents(out).map { $0["session"] as? String }, [builder.uuidString], wanted)
            // Only the agents are narrowed: the totals and documents stay the project's.
            XCTAssertEqual(out["totals"] as? NSDictionary, all["totals"] as? NSDictionary)
            XCTAssertEqual(out["documents"] as? NSArray, all["documents"] as? NSArray)
        }
    }

    func testANameSharedByTwoTerminalsKeepsBoth() async throws {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        try seed(db)
        let twin = UUID()
        try db.noteToolCall(project: project, session: twin, agent: "builder", at: usageDate(90), isCodeEdit: false)
        let out = try await run(["session": "builder"], docs(), KnowledgeUsageRecorder(database: db))
        XCTAssertEqual(agents(out).map { $0["session"] as? String }, [twin.uuidString, builder.uuidString])
    }

    func testAnUnknownSessionNamesTheAgentsThereAre() async throws {
        let (f, usage) = try seeded()
        for wanted in ["nobody", UUID().uuidString] {
            let message = await refusal(["session": wanted], f, usage)
            XCTAssertTrue(message.hasPrefix("docs_kb_usage: no agent \(wanted) in the last 30 days."), message)
            XCTAssertTrue(message.contains("reader (\(reader.uuidString)), Builder (\(builder.uuidString)), tests (\(worker.uuidString))"), message)
        }
        let empty = KnowledgeUsageRecorder(database: try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self)))
        let message = await refusal(["session": "nobody", "days": 1], f, empty)
        XCTAssertTrue(message.contains("no agent of this project was recorded in today"), message)
    }

    // MARK: Caps

    func testDocumentsAreCappedAt20AndAgentsAt50() async throws {
        let f = DocsFixture(self)
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        // Document n is opened n times, by one agent each time.
        for n in 1...25 {
            let slug = String(format: "doc-%02d", n)
            f.put("knowledge/\(slug).md", knowledgeText("Doc \(n)"))
            for _ in 0..<n { try db.record(event(.open, worker, "tests", at: usageDate(Double(n)), slug: slug)) }
        }
        f.put("knowledge/unread.md", knowledgeText("Unread"))
        var sessions: [UUID] = []
        for n in 0..<60 {
            let session = UUID()
            sessions.append(session)
            try db.noteToolCall(project: project, session: session, agent: "agent \(n)", at: usageDate(100 + Double(n)), isCodeEdit: false)
        }
        let usage = KnowledgeUsageRecorder(database: db)
        let out = try await run([:], f, usage)

        let documents = out["documents"] as? [[String: Any]] ?? []
        XCTAssertEqual(documents.map { $0["slug"] as? String }, (6...25).reversed().map { String(format: "doc-%02d", $0) })
        XCTAssertEqual(documents.first?["opens"] as? Int, 25)
        XCTAssertEqual(out["never_opened"] as? [String], ["unread"])
        XCTAssertEqual((out["totals"] as? [String: Int])?["opens"], 325, "the totals count what the lists leave out")

        XCTAssertEqual(agents(out).count, 50)
        XCTAssertEqual(agents(out).map { $0["session"] as? String }, sessions.reversed().prefix(50).map(\.uuidString), "latest first")

        // An agent the cap leaves out is still found by name.
        let first = try await run(["session": "agent 0"], f, usage)
        XCTAssertEqual(agents(first).map { $0["session"] as? String }, [sessions[0].uuidString])
    }

    // MARK: Without a recorder

    // MARK: Through the handlers

    private func handlers(_ fixture: GitFixture, usage: KnowledgeUsageRecorder?) -> DatabaseCommandHandlers {
        let repo = fixture.repo.path
        let project = self.project
        let settings = fixture.root.appendingPathComponent("settings", isDirectory: true)
        return ProjectDocsControlHandlers.make(
            hooks: ProjectDocsHandlerHooks(mainCheckout: { $0 == project ? repo : nil }),
            checkout: fixture.checkout, owners: FeatureOwners(directory: settings), settingsDirectory: settings, usage: usage)
    }

    private func gitFixture() throws -> GitFixture {
        let fixture = try GitFixture()
        AgentDocsFolders.useStorage(fixture.root.appendingPathComponent("ready-folders.json"))
        addTeardownBlock { AgentDocsFolders.useStorage(nil) }
        return fixture
    }

    func testTheHandlerAnswersForTheSocketsProjectOffTheMainThread() async throws {
        let fixture = try gitFixture()
        let docs = try await fixture.checkout.setUp(mainCheckout: fixture.repo)
        try fixture.write("knowledge/a.md", knowledgeText("Alpha"), in: docs)
        try fixture.write("knowledge/b.md", knowledgeText("Beta"), in: docs)

        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let start = Date().addingTimeInterval(-600)
        try seed(db) { start.addingTimeInterval($0) }
        let usage = KnowledgeUsageRecorder(database: db)
        // Something pending, so the report has to store first: never on the main thread.
        let wroteOnMain = Locked(false)
        db.willWrite = { if Thread.isMainThread { wroteOnMain.set(true) } }
        usage.record(event(.open, reader, "reader", at: Date(), slug: "b"))

        let request = Request(cmd: "docs_kb_usage", args: ["session": AnyCodable("reader")])
        let result = try await handlers(fixture, usage: usage).handle(request, CommandContext(projectID: project, sessionID: UUID()))
        let out = try XCTUnwrap(result?.value as? [String: Any])

        XCTAssertFalse(wroteOnMain.get())
        XCTAssertEqual(out["period_days"] as? Int, 30)
        XCTAssertEqual(agents(out).map { $0["agent"] as? String }, ["reader"])
        XCTAssertEqual(agents(out).first?["opened"] as? [String], ["INDEX", "b"])
        XCTAssertEqual((out["documents"] as? [[String: Any]])?.map { $0["slug"] as? String }, ["a", "b"])
        XCTAssertEqual(out["never_opened"] as? [String], [])
        let lastSeen = try XCTUnwrap(agents(out).first?["last_seen"] as? String)
        XCTAssertNotNil(ISO8601DateFormatter().date(from: lastSeen), lastSeen)
    }

    func testTheHandlerWithoutARecorderSaysAnalyticsIsUnavailable() async throws {
        let fixture = try gitFixture()
        _ = try await fixture.checkout.setUp(mainCheckout: fixture.repo)
        do {
            _ = try await handlers(fixture, usage: nil).handle(Request(cmd: "docs_kb_usage"), CommandContext(projectID: project, sessionID: UUID()))
            XCTFail("expected a refusal")
        } catch let error as CommandError {
            XCTAssertTrue(error.message.hasPrefix("docs_kb_usage: knowledge base analytics is unavailable"), error.message)
        }
    }
}

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ new: Value) { lock.lock(); value = new; lock.unlock() }
}
