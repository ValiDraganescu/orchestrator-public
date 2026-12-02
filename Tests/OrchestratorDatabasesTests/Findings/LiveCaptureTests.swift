import XCTest
@testable import OrchestratorDatabases

/// A capture against the throwaway server (`scripts/dbx-test-postgres.sh
/// start`), skipped unless `DBX_TEST_PORT` is set. The capture goes through
/// the app's own wire client (`PostgresConnector`); `psql` (found at
/// `DBX_TEST_PSQL` or in the nix store) only sets up the table and sends the
/// traffic, as another application would.
@MainActor
final class LiveCaptureTests: XCTestCase {
    func testACaptureFindsASeqScanOnABigTable() async throws {
        guard let portText = ProcessInfo.processInfo.environment["DBX_TEST_PORT"], let port = Int(portText) else {
            throw XCTSkip("DBX_TEST_PORT not set (scripts/dbx-test-postgres.sh start)")
        }
        let host = ProcessInfo.processInfo.environment["DBX_TEST_HOST"] ?? "127.0.0.1"
        let db = ProcessInfo.processInfo.environment["DBX_TEST_DB"] ?? "dbx_test"
        let psql = try XCTUnwrap(PsqlSession.findPsql(), "psql not found: set DBX_TEST_PSQL")
        let admin = PsqlSession(psql: psql, host: host, port: port, database: db, user: "postgres", readOnly: false)
        let table = "dbx_findings_live_\(UInt32.random(in: 0...UInt32.max))"
        _ = try admin.exec("""
            CREATE TABLE \(table) (id serial PRIMARY KEY, paid_at timestamptz NOT NULL, total int NOT NULL);
            INSERT INTO \(table) (paid_at, total) SELECT now() - (g || ' minutes')::interval, g FROM generate_series(1, 60000) g;
            ANALYZE \(table);
            """)
        defer { _ = try? admin.exec("DROP TABLE IF EXISTS \(table);") }
        try await Task.sleep(nanoseconds: 1_200_000_000) // table stats flush

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dbx-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DatabaseExplorerStore(repository: try DatabasesRepository(at: dir.appendingPathComponent("databases.sqlite")),
                                          connector: PostgresConnector())
        let conn = DatabaseConnection(projectID: UUID(), name: "dbx test", environment: .local, host: host, port: port, database: db,
                                      user: "postgres", passwordSource: .none)
        store.save(conn)

        let checks = await store.readiness(connectionID: conn.id)
        XCTAssertEqual(checks.first { $0.id == "pg_stat_statements" }?.level, .ok, "\(checks)")
        XCTAssertEqual(checks.first { $0.id == "generic_plans" }?.level, .ok)

        let capture = try await store.startCapture(connectionID: conn.id, window: 3_600, repeatWeekly: false)
        XCTAssertEqual(capture.mode, .statements)
        for days in 1...40 {
            _ = try admin.exec("SELECT id, total FROM \(table) WHERE paid_at >= now() - interval '\(days) minutes';")
        }
        store.stopCapture(capture.id, analyze: true)
        let deadline = Date().addingTimeInterval(60)
        while store.captures[conn.projectID]?.first?.status == .running, Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let done = try XCTUnwrap(store.captures[conn.projectID]?.first)
        XCTAssertEqual(done.status, .finished, done.message ?? "")
        let findings = store.findings(connectionID: conn.id)
        let scan = try XCTUnwrap(findings.first { $0.id == "queries/seq-scan/public.\(table)/paid_at" }, "\(findings.map(\.id))")
        XCTAssertTrue(scan.evidence.contains("No index on public.\(table) has paid_at as its leading column"), scan.evidence)
        XCTAssertTrue(scan.checkSQL.contains("EXPLAIN (GENERIC_PLAN)"))
        XCTAssertEqual(scan.seenOn, ["local"])
    }
}

/// A test-only `DatabaseSession` over `psql --csv`: one process per
/// statement, `default_transaction_read_only` on unless `readOnly` is
/// false. BEGIN / ROLLBACK are no-ops (no transaction spans processes).
final class PsqlSession: DatabaseSession, @unchecked Sendable {
    let psql: String
    let host: String
    let port: Int
    let database: String
    let user: String
    let readOnly: Bool

    init(psql: String, host: String, port: Int, database: String, user: String, readOnly: Bool = true) {
        self.psql = psql
        self.host = host
        self.port = port
        self.database = database
        self.user = user
        self.readOnly = readOnly
    }

    static func findPsql() -> String? {
        if let p = ProcessInfo.processInfo.environment["DBX_TEST_PSQL"], FileManager.default.isExecutableFile(atPath: p) { return p }
        let store = (try? FileManager.default.contentsOfDirectory(atPath: "/nix/store")) ?? []
        return store.filter { $0.contains("-postgresql-17") && !$0.hasSuffix(".drv") }.sorted()
            .map { "/nix/store/\($0)/bin/psql" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var serverVersion: String { "17" }
    var serverVersionNumber: Int { 170_000 }
    var isClosed: Bool { false }

    func run(_ sql: String, rowLimit: Int?) async throws -> QueryRun {
        let started = Date()
        var results: [StatementResult] = []
        for statement in SQLScript.split(sql) {
            let word = statement.prefix(8).uppercased()
            if word.hasPrefix("BEGIN") || word.hasPrefix("ROLLBACK") || word.hasPrefix("SET LOCAL") {
                results.append(StatementResult(commandTag: String(word)))
                continue
            }
            results.append(Self.parseCSV(try exec(statement + ";")))
        }
        return QueryRun(statements: results, duration: Date().timeIntervalSince(started), startedAt: started)
    }

    func cancel() async {}
    func close() async {}

    /// Runs a script; the CSV output of its last statement.
    func exec(_ script: String) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: psql)
        p.arguments = ["-X", "-q", "--csv", "-v", "ON_ERROR_STOP=1", "-P", "null=<NULL>", "-h", host, "-p", String(port), "-U", user, "-d", database]
        let input = Pipe(), output = Pipe(), errors = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = errors
        try p.run()
        let prefix = readOnly ? "SET default_transaction_read_only = on;\n" : ""
        input.fileHandleForWriting.write(Data((prefix + script + "\n").utf8))
        try input.fileHandleForWriting.close()
        let out = output.fileHandleForReading.readDataToEndOfFile()
        let err = errors.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw DatabaseClientError("psql: " + String(decoding: err, as: UTF8.self))
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// RFC 4180 CSV, header first; `<NULL>` is SQL NULL.
    static func parseCSV(_ text: String) -> StatementResult {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var chars = Array(text)
        if chars.last == "\n" { chars.removeLast() }
        guard !chars.isEmpty else { return StatementResult() }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if quoted {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" { field.append("\""); i += 1 } else { quoted = false }
                } else {
                    field.append(c)
                }
            } else if c == "\"" {
                quoted = true
            } else if c == "," {
                row.append(field); field = ""
            } else if c == "\n" {
                row.append(field); field = ""
                rows.append(row); row = []
            } else {
                field.append(c)
            }
            i += 1
        }
        row.append(field)
        rows.append(row)
        let header = rows.removeFirst()
        return StatementResult(columns: header.map { ResultColumn(name: $0, typeOID: 0) },
                               rows: rows.map { $0.map { $0 == "<NULL>" ? nil : $0 } }, commandTag: "SELECT \(rows.count)")
    }
}

struct PsqlConnector: DatabaseConnector {
    let psql: String
    func connect(_ connection: DatabaseConnection, password: String?) async throws -> DatabaseSession {
        PsqlSession(psql: psql, host: connection.host, port: connection.port, database: connection.database, user: connection.user)
    }
}
