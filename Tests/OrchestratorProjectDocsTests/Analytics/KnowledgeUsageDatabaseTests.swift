import SQLite3
import XCTest
@testable import OrchestratorProjectDocs

/// A database file in a temp folder, removed when the test ends.
func knowledgeUsageDatabaseURL(_ test: XCTestCase) -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kb-analytics-\(UUID().uuidString)", isDirectory: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    return folder.appendingPathComponent("kb-analytics.sqlite")
}

/// Whole seconds, so a date survives the round trip through a REAL column exactly.
func usageDate(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }

final class KnowledgeUsageDatabaseTests: XCTestCase {
    private let project = UUID()
    private let session = UUID()

    private func event(_ kind: KnowledgeUsageEvent.Kind, at: TimeInterval, project: UUID? = nil, slug: String? = nil) -> KnowledgeUsageEvent {
        KnowledgeUsageEvent(at: usageDate(at), project: project ?? self.project, session: session, agent: "tests", kind: kind, source: .file, slug: slug)
    }

    func testEveryFieldRoundTripsAndIDsAreAssigned() throws {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let search = KnowledgeUsageEvent(at: usageDate(1), project: project, session: session, agent: "worker 1", kind: .search, source: .tool,
                                         query: "retry \"limits\"; DROP TABLE events;--", hits: ["deploy-rollout", "batch-limits"], hitCount: 2)
        let open = KnowledgeUsageEvent(at: usageDate(2), project: project, session: nil, kind: .open, source: .shell, slug: "INDEX")
        let index = KnowledgeUsageEvent(at: usageDate(3), project: project, session: session, agent: "w", kind: .index, source: .launch, hitCount: 14)
        let empty = KnowledgeUsageEvent(at: usageDate(4), project: project, session: session, kind: .search, source: .tool, query: "nothing", hitCount: 0)
        for e in [search, open, index, empty] { try db.record(e) }
        try db.record(KnowledgeUsageEvent(at: usageDate(5), project: project, session: session, kind: .check, source: .tool))
        try db.record(KnowledgeUsageEvent(at: usageDate(6), project: project, session: session, kind: .write, source: .file, slug: "a"))

        let stored = try db.events(project: project, since: nil)
        XCTAssertEqual(stored.map(\.id), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(stored.prefix(4).map { e -> KnowledgeUsageEvent in var copy = e; copy.id = 0; return copy }, [search, open, index, empty])
        XCTAssertEqual(stored.map(\.kind), [.search, .open, .index, .search, .check, .write])
        XCTAssertEqual(stored.map(\.source), [.tool, .shell, .launch, .tool, .tool, .file])
    }

    func testAQueryIsCutAt500CharactersAndHitsAt30() throws {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let hits = (0..<40).map { "doc-\($0)" }
        try db.record(KnowledgeUsageEvent(at: usageDate(0), project: project, session: session, kind: .search, source: .tool,
                                          query: String(repeating: "é", count: 700), hits: hits, hitCount: 40))
        let stored = try XCTUnwrap(try db.events(project: project, since: nil).first)
        XCTAssertEqual(stored.query, String(repeating: "é", count: 500))
        XCTAssertEqual(stored.hits, Array(hits.prefix(30)))
        XCTAssertEqual(stored.hitCount, 40)
    }

    func testReopeningTheFileKeepsEverything() throws {
        let url = knowledgeUsageDatabaseURL(self)
        do {
            let db = try KnowledgeUsageDatabase(url: url)
            try db.record(event(.open, at: 1, slug: "a"))
            try db.noteToolCall(project: project, session: session, agent: "tests", at: usageDate(1), isCodeEdit: true)
        }
        let again = try KnowledgeUsageDatabase(url: url)
        XCTAssertEqual(try again.events(project: project, since: nil).map(\.slug), ["a"])
        XCTAssertEqual(try again.agents(project: project, since: nil).map(\.codeEdits), [1])
        try again.record(event(.open, at: 2, slug: "b"))
        XCTAssertEqual(try again.events(project: project, since: nil).map(\.id), [1, 2])
    }

    func testSinceKeepsEventsFromThatMomentOnOldestFirst() throws {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        for (at, slug) in [(30.0, "c"), (10.0, "a"), (20.0, "b")] { try db.record(event(.open, at: at, slug: slug)) }
        XCTAssertEqual(try db.events(project: project, since: nil).map(\.slug), ["a", "b", "c"])
        XCTAssertEqual(try db.events(project: project, since: usageDate(20)).map(\.slug), ["b", "c"])
        XCTAssertEqual(try db.events(project: project, since: usageDate(21)).map(\.slug), ["c"])
        XCTAssertEqual(try db.events(project: project, since: usageDate(31)).map(\.slug), [])
    }

    func testIndexEventsBeforeAMoment() throws {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        try db.record(KnowledgeUsageEvent(at: usageDate(1), project: project, session: session, kind: .index, source: .launch, hitCount: 3))
        try db.record(event(.open, at: 2, slug: "a"))
        try db.record(KnowledgeUsageEvent(at: usageDate(9), project: project, session: session, kind: .index, source: .launch, hitCount: 3))
        XCTAssertEqual(try db.indexEvents(project: project, before: usageDate(9)).map(\.at), [usageDate(1)])
        XCTAssertEqual(try db.indexEvents(project: UUID(), before: usageDate(9)).count, 0)
    }

    func testTwoProjectsAreKeptApart() throws {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let other = UUID()
        try db.record(event(.open, at: 1, slug: "mine"))
        try db.record(event(.open, at: 2, project: other, slug: "theirs"))
        try db.noteToolCall(project: project, session: session, agent: "a", at: usageDate(1), isCodeEdit: false)
        try db.noteToolCall(project: other, session: session, agent: "b", at: usageDate(2), isCodeEdit: true)
        XCTAssertEqual(try db.events(project: project, since: nil).map(\.slug), ["mine"])
        XCTAssertEqual(try db.events(project: other, since: nil).map(\.slug), ["theirs"])
        XCTAssertEqual(try db.agents(project: project, since: nil).map(\.agent), ["a"])
        XCTAssertEqual(try db.agents(project: other, since: nil).map(\.codeEdits), [1])
        XCTAssertEqual(try db.agents(project: UUID(), since: nil), [])
    }

    func testToolCallsAddUpOnTheAgentsRow() throws {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        try db.noteToolCall(project: project, session: session, agent: "first name", at: usageDate(10), isCodeEdit: false)
        try db.noteToolCall(project: project, session: session, agent: "renamed", at: usageDate(30), isCodeEdit: true)
        try db.noteToolCall(project: project, session: session, agent: "", at: usageDate(20), isCodeEdit: true)
        try db.noteToolCall(project: project, session: session, agent: "", at: usageDate(5), isCodeEdit: false)
        XCTAssertEqual(try db.agents(project: project, since: nil), [AgentWorkRecord(
            project: project, session: session, agent: "renamed", firstSeen: usageDate(5), lastSeen: usageDate(30),
            toolCalls: 4, codeEdits: 2, firstCodeEditAt: usageDate(20)
        )])

        let reader = UUID()
        try db.noteToolCall(project: project, session: reader, agent: "reader", at: usageDate(40), isCodeEdit: false)
        XCTAssertEqual(try db.agents(project: project, since: nil).map(\.agent), ["reader", "renamed"], "latest first")
        XCTAssertNil(try db.agents(project: project, since: nil).first?.firstCodeEditAt)
        XCTAssertEqual(try db.agents(project: project, since: usageDate(30)).map(\.agent), ["reader", "renamed"], "lastSeen >= since")
        XCTAssertEqual(try db.agents(project: project, since: usageDate(31)).map(\.agent), ["reader"])
    }

    func testABatchIsOneTransaction() throws {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        XCTAssertEqual(db.writeTransactions, 0)
        let calls = AgentToolCalls(project: project, session: session, agent: "a", firstSeen: usageDate(1), lastSeen: usageDate(9),
                                   toolCalls: 7, codeEdits: 2, firstCodeEditAt: usageDate(3))
        try db.write(events: (0..<50).map { event(.open, at: Double($0), slug: "d\($0)") }, agents: [calls, calls])
        XCTAssertEqual(db.writeTransactions, 1)
        XCTAssertEqual(try db.events(project: project, since: nil).count, 50)
        XCTAssertEqual(try db.agents(project: project, since: nil).map(\.toolCalls), [14])
        try db.write(events: [], agents: [])
        XCTAssertEqual(db.writeTransactions, 1, "nothing to store, nothing written")
    }

    func testAFailedBatchStoresNothing() throws {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        struct Full: Error {}
        db.willWrite = { throw Full() }
        XCTAssertThrowsError(try db.record(event(.open, at: 1, slug: "a")))
        db.willWrite = nil
        XCTAssertEqual(try db.events(project: project, since: nil), [])
    }

    func testTheFileIsWALAtTheCurrentSchemaVersionAndANewerFileIsRefusedUntouched() throws {
        let url = knowledgeUsageDatabaseURL(self)
        do {
            let db = try KnowledgeUsageDatabase(url: url)
            try db.record(event(.open, at: 1, slug: "a"))
        }
        XCTAssertEqual(try scalar(url, "SELECT version FROM schema_meta WHERE id = 1;"), "2")
        XCTAssertEqual(try scalar(url, "PRAGMA journal_mode;"), "wal")

        _ = try scalar(url, "UPDATE schema_meta SET version = 9;")
        XCTAssertThrowsError(try KnowledgeUsageDatabase(url: url)) { error in
            guard case KnowledgeUsageDatabaseError.fromFutureSchema(version: 9) = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(try scalar(url, "SELECT count(*) FROM events;"), "1", "its rows are left alone")
        XCTAssertEqual(try scalar(url, "SELECT version FROM schema_meta WHERE id = 1;"), "9")
    }

    func testTheDefaultFileIsInAppSupport() {
        let url = KnowledgeUsageDatabase.defaultURL()
        XCTAssertEqual(url.lastPathComponent, "kb-analytics.sqlite")
        XCTAssertTrue(url.path.contains("/Application Support/"), url.path)
    }

    /// Runs one statement on the file and returns its first column as text.
    private func scalar(_ url: URL, _ sql: String) throws -> String? {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let db = handle else { throw KnowledgeUsageDatabaseError.database("open") }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw KnowledgeUsageDatabaseError.database(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW, let text = sqlite3_column_text(s, 0) else { return nil }
        return String(cString: text)
    }
}
