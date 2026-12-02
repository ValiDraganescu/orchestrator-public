import XCTest
@testable import OrchestratorDatabases

/// A Postgres stand-in that answers the capture's reads by what they ask
/// for: a server whose `SELECT … FROM invoices WHERE paid_at >= $1` shape
/// grows by 100 calls per reading and whose plan scans invoices.
final class FakeStatsServer: @unchecked Sendable {
    private let lock = NSLock()
    private var readingsServed = 0
    var statementsOn = true

    func respond(to statement: String) -> StatementResult {
        lock.lock(); defer { lock.unlock() }
        let s = statement
        if s.hasPrefix("BEGIN") || s.hasPrefix("ROLLBACK") || s.hasPrefix("SET LOCAL") { return StatementResult(commandTag: "SET") }
        if s.contains("current_setting('server_version_num')") {
            return StatementResult(rows: [["170002", "f", statementsOn ? "1.11" : nil, statementsOn ? "5000" : nil, "on", "f", "t",
                                           "1700000000", "1700000000", "app", "billing", "auto"]])
        }
        if s.contains("count(*) FILTER") { return StatementResult(rows: [["12", "0"]]) }
        if s.contains("pg_stat_statements_info") || s.contains("NULL::bigint, NULL::float8") {
            return StatementResult(rows: [["1700000000", statementsOn ? "0" : nil, statementsOn ? "1700000000" : nil]])
        }
        if s.contains("FROM pg_stat_statements") {
            readingsServed += 1
            let n = Int64(readingsServed)
            return StatementResult(rows: [
                ["1", "10", "5", "SELECT id FROM invoices WHERE paid_at >= $1", "\(n * 100)", "\(Double(n) * 9_000)", "\(n * 100)", "10", "5", "1"],
                ["2", "10", "5", "SELECT 1", "\(n * 1_000)", "\(Double(n) * 100)", "\(n * 1_000)", "0", "0", "0"],
            ])
        }
        if s.contains("FROM pg_stat_user_tables") {
            return StatementResult(rows: [["public", "invoices", "\(readingsServed * 100)", "0", "5", "318000", "100", "50", nil, nil, nil]])
        }
        if s.contains("FROM pg_stat_user_indexes") { return StatementResult(rows: [["public", "invoices", "invoices_pkey", "5", "8192"]]) }
        if s.contains("pg_table_size") {
            return StatementResult(rows: [["public", "invoices", "300000000", "id\u{1F}paid_at\u{1F}total"]])
        }
        if s.contains("FROM pg_index i") {
            return StatementResult(rows: [["public", "invoices", "invoices_pkey", "t", "t", "t", "t", "btree", nil,
                                           "CREATE UNIQUE INDEX invoices_pkey ON public.invoices USING btree (id)", "8192", "id"]])
        }
        if s.contains("contype = 'f'") { return StatementResult() }
        if s.contains("min(xact_start)") { return StatementResult(rows: [[nil]]) }
        if s.contains("EXPLAIN") && s.contains("invoices") {
            return StatementResult(rows: [[#"[{"Plan": {"Node Type": "Seq Scan", "Relation Name": "invoices", "Schema": "public", "Alias": "invoices", "Filter": "(invoices.paid_at >= $1)", "Plan Rows": 1000}}]"#]])
        }
        if s.contains("EXPLAIN") { return StatementResult(rows: [[#"[{"Plan": {"Node Type": "Result"}}]"#]]) }
        if s.contains("pg_stat_activity") { return StatementResult() }
        return StatementResult()
    }
}

final class FakeStatsSession: DatabaseSession, @unchecked Sendable {
    let server: FakeStatsServer
    init(server: FakeStatsServer) { self.server = server }
    var serverVersion: String { "17.2" }
    var serverVersionNumber: Int { 170_002 }
    var isClosed: Bool { false }
    func run(_ sql: String, rowLimit: Int?) async throws -> QueryRun {
        QueryRun(statements: SQLScript.split(sql).map(server.respond), duration: 0, startedAt: Date())
    }
    func cancel() async {}
    func close() async {}
}

struct FakeStatsConnector: DatabaseConnector {
    let server: FakeStatsServer
    func connect(_ connection: DatabaseConnection, password: String?) async throws -> DatabaseSession {
        FakeStatsSession(server: server)
    }
}

@MainActor
final class CaptureLifecycleTests: XCTestCase {
    private var dir: URL!
    private let saved = (CaptureRunner.hour, CaptureRunner.tick, CaptureRunner.minimumWindow)

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("dbx-findings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        CaptureRunner.hour = 0.2
        CaptureRunner.tick = 0.05
        CaptureRunner.minimumWindow = 0.1
    }

    override func tearDown() async throws {
        (CaptureRunner.hour, CaptureRunner.tick, CaptureRunner.minimumWindow) = saved
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeStore(_ server: FakeStatsServer) throws -> DatabaseExplorerStore {
        let repo = try DatabasesRepository(at: dir.appendingPathComponent("databases.sqlite"))
        return DatabaseExplorerStore(repository: repo, connector: FakeStatsConnector(server: server))
    }

    private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    func testACaptureReadsHourlyFinishesAnalyzesAndRepeats() async throws {
        let server = FakeStatsServer()
        let store = try makeStore(server)
        let projectID = UUID()
        let conn = DatabaseConnection(projectID: projectID, name: "billing", environment: .prod, database: "billing", user: "app",
                                      passwordSource: .none)
        store.save(conn)

        let checks = await store.readiness(connectionID: conn.id)
        XCTAssertFalse(checks.contains { $0.level == .blocking }, "\(checks)")

        let capture = try await store.startCapture(connectionID: conn.id, window: 0.7, repeatWeekly: true)
        XCTAssertEqual(capture.mode, .statements)
        XCTAssertEqual(store.runningCapture(connectionID: conn.id)?.id, capture.id)
        do {
            _ = try await store.startCapture(connectionID: conn.id, window: 1, repeatWeekly: false)
            XCTFail("a second capture on the same connection must be refused")
        } catch {}

        await waitUntil { store.captures[projectID]?.first { $0.id == capture.id }?.status == .finished }
        let done = try XCTUnwrap(store.captures[projectID]?.first { $0.id == capture.id })
        XCTAssertEqual(done.status, .finished, done.message ?? "")
        XCTAssertGreaterThanOrEqual(done.readings, 3)
        let summary = try XCTUnwrap(done.summary)
        XCTAssertEqual(summary.queryShapes, 2)
        XCTAssertGreaterThan(summary.totalTimeMs, 0)

        let found = store.findings(connectionID: conn.id)
        let scan = try XCTUnwrap(found.first { $0.id == "queries/seq-scan/public.invoices/paid_at" }, "\(found.map(\.id))")
        XCTAssertEqual(scan.seenOn, ["prod primary"])
        XCTAssertEqual(scan.captureID, capture.id)
        XCTAssertFalse(scan.isNew, "the first capture marks nothing new")

        let next = try XCTUnwrap(store.captures[projectID]?.first { $0.id != capture.id })
        XCTAssertTrue(next.isScheduled)
        XCTAssertEqual(next.repeatsWeekly, true)
        XCTAssertEqual(next.startedAt.timeIntervalSince(capture.startedAt), 7 * 86_400, accuracy: 1)
        store.stopCapture(next.id, analyze: false)
        await waitUntil { store.captures[projectID]?.first { $0.id == next.id }?.status == .cancelled }
        XCTAssertEqual(store.captures[projectID]?.first { $0.id == next.id }?.status, .cancelled)

        // Set aside survives the next run of the checks.
        store.setFindingAside(scan, reason: "known, batch job")
        XCTAssertEqual(store.findings(connectionID: conn.id).first { $0.id == scan.id }?.status, .setAside)
    }

    func testARunningCaptureResumesAfterRelaunchAndFinishes() async throws {
        let server = FakeStatsServer()
        let store = try makeStore(server)
        let projectID = UUID()
        let conn = DatabaseConnection(projectID: projectID, name: "local", database: "app", user: "app", passwordSource: .none)
        store.save(conn)
        CaptureRunner.hour = 3_600
        // Left running by a previous run of the app that quit right after
        // the first reading; the window ended an hour ago.
        let startedAt = Date().addingTimeInterval(-3 * 3_600)
        let capture = Capture(projectID: projectID, connectionID: conn.id, mode: .statements, startedAt: startedAt,
                              endsAt: startedAt.addingTimeInterval(2 * 3_600), readings: 1)
        try store.repository?.upsert(capture)
        try store.repository?.addReading(CaptureReading(
            takenAt: startedAt, serverStartedAt: Date(timeIntervalSince1970: 1_700_000_000), statementsResetAt: nil, deallocations: nil,
            statements: [Fixture.stmt(1, "SELECT id FROM invoices WHERE paid_at >= $1", calls: 0, ms: 0)], tables: [], indexes: []),
            captureID: capture.id)

        let relaunched = try makeStore(server)
        relaunched.resumeCaptures()
        await waitUntil { relaunched.captures[projectID]?.first?.status == .finished }
        let done = try XCTUnwrap(relaunched.captures[projectID]?.first)
        XCTAssertEqual(done.status, .finished, done.message ?? "")
        XCTAssertEqual(done.readings, 2)
        XCTAssertEqual(done.missedReadings, 1, "the hourly slot slept through is counted")
    }

    func testSamplingWhenPgStatStatementsIsOff() async throws {
        let server = FakeStatsServer()
        server.statementsOn = false
        let store = try makeStore(server)
        let conn = DatabaseConnection(projectID: UUID(), name: "staging", environment: .staging, database: "app", user: "app",
                                      passwordSource: .none)
        store.save(conn)
        let checks = await store.readiness(connectionID: conn.id)
        XCTAssertEqual(checks.first { $0.id == "pg_stat_statements" }?.level, .warning)
        XCTAssertNotNil(checks.first { $0.id == "pg_stat_statements" }?.request)
        let capture = try await store.startCapture(connectionID: conn.id, window: 60, repeatWeekly: false)
        XCTAssertEqual(capture.mode, .sampling)
        XCTAssertNotNil(capture.message)
        store.stopCapture(capture.id, analyze: true)
        await waitUntil { store.captures[conn.projectID]?.first?.status != .running }
        XCTAssertEqual(store.captures[conn.projectID]?.first?.status, .finished)
        XCTAssertNotNil(store.findings(connectionID: conn.id).first { $0.id == "readiness/pg-stat-statements-off" })
    }
}
