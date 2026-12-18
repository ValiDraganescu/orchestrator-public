import Foundation
import SQLite3
import OrchestratorCore

// `<App Support>/databases.sqlite` — the Databases tool window for every project
// (app-global store, rows scoped by `RootProject.id`, like
// `pull-requests.sqlite`). Same conventions as `PullRequestDatabase`: raw
// sqlite3, WAL, a `schema_meta` version row, backup before a migration,
// refuse a from-future file, one recursive lock around every sqlite3_*
// call. Rows are JSON documents (the models are Codable) with the columns
// the queries filter on pulled out beside them. Passwords are never here.

public enum DatabasesRepositoryError: Error, LocalizedError {
    case database(String)
    case fromFutureSchema(version: Int, backupPath: String?)

    public var errorDescription: String? {
        switch self {
        case .database(let msg): return "databases.sqlite: \(msg)"
        case .fromFutureSchema(let v, _): return "databases.sqlite was written by a newer Orchestrator (schema v\(v))"
        }
    }
}

/// ISO-8601 formatters for the JSON documents (formatters are thread-safe
/// for formatting and parsing once configured).
enum DatesISO {
    nonisolated(unsafe) static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) static let whole = ISO8601DateFormatter()
}

public final class DatabasesRepository: @unchecked Sendable {
    /// v1: connections, query presets + versions, inbox, approvals,
    /// captures + readings, findings, console history.
    public static let currentSchemaVersion = 1

    public static var defaultURL: URL {
        Persistence.stateDirectory.appendingPathComponent("databases.sqlite")
    }

    public let databaseURL: URL
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        // Fractional seconds: capture windows and readings are compared
        // to the instant (a whole-second date can shrink a window to 0).
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(DatesISO.fractional.string(from: date))
        }
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        // Reads both the fractional form and the whole-second one rows
        // written before it carry.
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let text = try c.decode(String.self)
            if let date = DatesISO.fractional.date(from: text) ?? DatesISO.whole.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not an ISO-8601 date: \(text)")
        }
        return d
    }()

    public init(at databaseURL: URL = DatabasesRepository.defaultURL) throws {
        self.databaseURL = databaseURL
        try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed (rc=\(rc))"
            if let h = handle { sqlite3_close(h) }
            throw DatabasesRepositoryError.database(msg)
        }
        db = opened
        sqlite3_busy_timeout(opened, 2_000)
        try execute("PRAGMA journal_mode = WAL;")

        let onDisk = try readSchemaVersion()
        if onDisk == nil {
            for sql in Self.schema { try execute(sql) }
            try execute("INSERT INTO schema_meta (version) VALUES (\(Self.currentSchemaVersion));")
        } else if let v = onDisk, v > Self.currentSchemaVersion {
            let backup = Self.backup(databaseURL: databaseURL, reason: "from-future-v\(v)")
            sqlite3_close(opened)
            db = nil
            throw DatabasesRepositoryError.fromFutureSchema(version: v, backupPath: backup)
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    static let schema: [String] = [
        "CREATE TABLE schema_meta (version INTEGER NOT NULL);",
        """
        CREATE TABLE connections (
            id TEXT PRIMARY KEY, project_id TEXT NOT NULL, sort INTEGER NOT NULL DEFAULT 0, doc TEXT NOT NULL);
        """,
        "CREATE INDEX connections_project ON connections (project_id);",
        """
        CREATE TABLE query_presets (
            project_id TEXT NOT NULL, query_id TEXT NOT NULL, doc TEXT NOT NULL,
            PRIMARY KEY (project_id, query_id));
        """,
        """
        CREATE TABLE query_versions (
            id INTEGER PRIMARY KEY AUTOINCREMENT, project_id TEXT NOT NULL, query_id TEXT NOT NULL,
            saved_at REAL NOT NULL, doc TEXT NOT NULL);
        """,
        "CREATE INDEX query_versions_query ON query_versions (project_id, query_id, saved_at);",
        """
        CREATE TABLE inbox (
            id TEXT PRIMARY KEY, project_id TEXT NOT NULL, status TEXT NOT NULL, created_at REAL NOT NULL, doc TEXT NOT NULL);
        """,
        "CREATE INDEX inbox_project ON inbox (project_id, status, created_at);",
        """
        CREATE TABLE approvals (
            id TEXT PRIMARY KEY, project_id TEXT NOT NULL, connection_id TEXT NOT NULL, status TEXT NOT NULL,
            created_at REAL NOT NULL, doc TEXT NOT NULL);
        """,
        "CREATE INDEX approvals_project ON approvals (project_id, status, created_at);",
        """
        CREATE TABLE captures (
            id TEXT PRIMARY KEY, project_id TEXT NOT NULL, connection_id TEXT NOT NULL, status TEXT NOT NULL,
            started_at REAL NOT NULL, doc TEXT NOT NULL);
        """,
        "CREATE INDEX captures_project ON captures (project_id, connection_id, started_at);",
        """
        CREATE TABLE capture_readings (
            id INTEGER PRIMARY KEY AUTOINCREMENT, capture_id TEXT NOT NULL, taken_at REAL NOT NULL, doc BLOB NOT NULL);
        """,
        "CREATE INDEX capture_readings_capture ON capture_readings (capture_id, taken_at);",
        """
        CREATE TABLE findings (
            project_id TEXT NOT NULL, connection_id TEXT NOT NULL, id TEXT NOT NULL, status TEXT NOT NULL,
            doc TEXT NOT NULL, PRIMARY KEY (project_id, connection_id, id));
        """,
        """
        CREATE TABLE console_history (
            id INTEGER PRIMARY KEY AUTOINCREMENT, project_id TEXT NOT NULL, connection_id TEXT NOT NULL,
            ran_at REAL NOT NULL, sql TEXT NOT NULL, duration_ms REAL, outcome TEXT NOT NULL);
        """,
        "CREATE INDEX console_history_project ON console_history (project_id, connection_id, ran_at);",
    ]

    // MARK: - Connections

    public func connections(projectID: UUID) throws -> [DatabaseConnection] {
        try documents("SELECT doc FROM connections WHERE project_id = ? ORDER BY sort, rowid;", [projectID.uuidString])
    }

    public func allConnections() throws -> [DatabaseConnection] {
        try documents("SELECT doc FROM connections ORDER BY project_id, sort, rowid;", [])
    }

    public func upsert(_ connection: DatabaseConnection, sort: Int = 0) throws {
        try run("""
            INSERT INTO connections (id, project_id, sort, doc) VALUES (?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET project_id = excluded.project_id, doc = excluded.doc;
            """, [connection.id.uuidString, connection.projectID.uuidString, sort, try json(connection)])
    }

    public func deleteConnection(_ id: UUID) throws {
        try run("DELETE FROM connections WHERE id = ?;", [id.uuidString])
    }

    // MARK: - Saved query presets + versions

    public func presets(projectID: UUID, queryID: String) throws -> [QueryPreset] {
        let docs: [[QueryPreset]] = try documents(
            "SELECT doc FROM query_presets WHERE project_id = ? AND query_id = ?;", [projectID.uuidString, queryID])
        return docs.first ?? []
    }

    public func setPresets(_ presets: [QueryPreset], projectID: UUID, queryID: String) throws {
        try run("""
            INSERT INTO query_presets (project_id, query_id, doc) VALUES (?, ?, ?)
            ON CONFLICT(project_id, query_id) DO UPDATE SET doc = excluded.doc;
            """, [projectID.uuidString, queryID, try json(presets)])
    }

    /// Keeps the file's text as it was before a change. Never pruned.
    public func addVersion(projectID: UUID, queryID: String, fileText: String, author: QueryAuthor, at date: Date = Date()) throws {
        struct Doc: Codable { var fileText: String; var author: QueryAuthor }
        try run("INSERT INTO query_versions (project_id, query_id, saved_at, doc) VALUES (?, ?, ?, ?);",
                [projectID.uuidString, queryID, date.timeIntervalSince1970, try json(Doc(fileText: fileText, author: author))])
    }

    public func versions(projectID: UUID, queryID: String) throws -> [SavedQueryVersion] {
        struct Doc: Codable { var fileText: String; var author: QueryAuthor }
        return try rows("SELECT id, saved_at, doc FROM query_versions WHERE project_id = ? AND query_id = ? ORDER BY saved_at DESC;",
                        [projectID.uuidString, queryID]) { stmt in
            let doc: Doc = try self.decode(Self.text(stmt, 2))
            return SavedQueryVersion(id: sqlite3_column_int64(stmt, 0), projectID: projectID, queryID: queryID, fileText: doc.fileText,
                                     author: doc.author, savedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)))
        }
    }

    // MARK: - Inbox

    public func inbox(projectID: UUID, includeClosed: Bool = false) throws -> [InboxItem] {
        if includeClosed {
            return try documents("SELECT doc FROM inbox WHERE project_id = ? ORDER BY created_at DESC;", [projectID.uuidString])
        }
        return try documents("SELECT doc FROM inbox WHERE project_id = ? AND status = 'open' ORDER BY created_at DESC;", [projectID.uuidString])
    }

    public func inboxItem(_ id: UUID) throws -> InboxItem? {
        try documents("SELECT doc FROM inbox WHERE id = ?;", [id.uuidString]).first
    }

    public func upsert(_ item: InboxItem) throws {
        try run("""
            INSERT INTO inbox (id, project_id, status, created_at, doc) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET status = excluded.status, doc = excluded.doc;
            """, [item.id.uuidString, item.projectID.uuidString, item.status.rawValue, item.createdAt.timeIntervalSince1970, try json(item)])
    }

    // MARK: - Approvals

    public func approvals(projectID: UUID, pendingOnly: Bool) throws -> [WriteApproval] {
        if pendingOnly {
            return try documents("SELECT doc FROM approvals WHERE project_id = ? AND status = 'pending' ORDER BY created_at;", [projectID.uuidString])
        }
        return try documents("SELECT doc FROM approvals WHERE project_id = ? ORDER BY created_at DESC LIMIT 200;", [projectID.uuidString])
    }

    public func approval(_ id: UUID) throws -> WriteApproval? {
        try documents("SELECT doc FROM approvals WHERE id = ?;", [id.uuidString]).first
    }

    public func upsert(_ approval: WriteApproval) throws {
        try run("""
            INSERT INTO approvals (id, project_id, connection_id, status, created_at, doc) VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET status = excluded.status, doc = excluded.doc;
            """, [approval.id.uuidString, approval.projectID.uuidString, approval.connectionID.uuidString, approval.status.rawValue,
                  approval.createdAt.timeIntervalSince1970, try json(approval)])
    }

    /// Pending approvals left over from a previous run can't be answered
    /// any more (the agent's call returned long ago): mark them expired.
    public func expirePendingApprovals() throws {
        let pending: [WriteApproval] = try documents("SELECT doc FROM approvals WHERE status = 'pending';", [])
        for var a in pending {
            a.status = .expired
            a.outcome = "Orchestrator quit before a decision."
            try upsert(a)
        }
    }

    // MARK: - Captures

    public func captures(projectID: UUID, connectionID: UUID? = nil) throws -> [Capture] {
        if let connectionID {
            return try documents("SELECT doc FROM captures WHERE project_id = ? AND connection_id = ? ORDER BY started_at DESC;",
                                 [projectID.uuidString, connectionID.uuidString])
        }
        return try documents("SELECT doc FROM captures WHERE project_id = ? ORDER BY started_at DESC;", [projectID.uuidString])
    }

    public func runningCaptures() throws -> [Capture] {
        try documents("SELECT doc FROM captures WHERE status = 'running';", [])
    }

    public func upsert(_ capture: Capture) throws {
        try run("""
            INSERT INTO captures (id, project_id, connection_id, status, started_at, doc) VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET status = excluded.status, doc = excluded.doc;
            """, [capture.id.uuidString, capture.projectID.uuidString, capture.connectionID.uuidString, capture.status.rawValue,
                  capture.startedAt.timeIntervalSince1970, try json(capture)])
    }

    public func addReading(_ reading: CaptureReading, captureID: UUID) throws {
        try run("INSERT INTO capture_readings (capture_id, taken_at, doc) VALUES (?, ?, ?);",
                [captureID.uuidString, reading.takenAt.timeIntervalSince1970, try json(reading)])
    }

    public func readings(captureID: UUID) throws -> [CaptureReading] {
        try documents("SELECT doc FROM capture_readings WHERE capture_id = ? ORDER BY taken_at;", [captureID.uuidString])
    }

    // MARK: - Findings

    public func findings(projectID: UUID) throws -> [DatabaseFinding] {
        try documents("SELECT doc FROM findings WHERE project_id = ?;", [projectID.uuidString])
    }

    public func upsert(_ finding: DatabaseFinding) throws {
        try run("""
            INSERT INTO findings (project_id, connection_id, id, status, doc) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(project_id, connection_id, id) DO UPDATE SET status = excluded.status, doc = excluded.doc;
            """, [finding.projectID.uuidString, finding.connectionID.uuidString, finding.id, finding.status.rawValue, try json(finding)])
    }

    // MARK: - Console history

    public struct HistoryEntry: Hashable, Sendable, Identifiable {
        public var id: Int64
        public var connectionID: UUID
        public var ranAt: Date
        public var sql: String
        public var durationMs: Double?
        /// `SELECT 5`, `error: …`, `cancelled`.
        public var outcome: String
    }

    public func addHistory(projectID: UUID, connectionID: UUID, sql: String, durationMs: Double?, outcome: String, at date: Date = Date()) throws {
        try run("INSERT INTO console_history (project_id, connection_id, ran_at, sql, duration_ms, outcome) VALUES (?, ?, ?, ?, ?, ?);",
                [projectID.uuidString, connectionID.uuidString, date.timeIntervalSince1970, sql, durationMs as Any, outcome])
    }

    public func history(projectID: UUID, connectionID: UUID, limit: Int = 200) throws -> [HistoryEntry] {
        try rows("SELECT id, ran_at, sql, duration_ms, outcome FROM console_history WHERE project_id = ? AND connection_id = ? ORDER BY ran_at DESC LIMIT ?;",
                 [projectID.uuidString, connectionID.uuidString, limit]) { stmt in
            HistoryEntry(id: sqlite3_column_int64(stmt, 0), connectionID: connectionID,
                         ranAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)), sql: Self.text(stmt, 2),
                         durationMs: sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 3),
                         outcome: Self.text(stmt, 4))
        }
    }

    // MARK: - sqlite plumbing

    private func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ text: String) throws -> T {
        try decoder.decode(T.self, from: Data(text.utf8))
    }

    private func documents<T: Decodable>(_ sql: String, _ args: [Any]) throws -> [T] {
        try rows(sql, args) { stmt in try self.decode(Self.text(stmt, 0)) }
    }

    private static func text(_ stmt: OpaquePointer, _ col: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: c)
    }

    private func rows<T>(_ sql: String, _ args: [Any], _ map: (OpaquePointer) throws -> T) throws -> [T] {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        var out: [T] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { out.append(try map(stmt)); continue }
            if rc == SQLITE_DONE { break }
            throw DatabasesRepositoryError.database(String(cString: sqlite3_errmsg(db)))
        }
        return out
    }

    private func run(_ sql: String, _ args: [Any]) throws {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw DatabasesRepositoryError.database(String(cString: sqlite3_errmsg(db)))
        }
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func prepare(_ sql: String, _ args: [Any]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabasesRepositoryError.database(String(cString: sqlite3_errmsg(db)))
        }
        for (i, arg) in args.enumerated() {
            let idx = Int32(i + 1)
            switch arg {
            case let v as String: sqlite3_bind_text(stmt, idx, v, -1, Self.transient)
            case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
            case let v as Int64: sqlite3_bind_int64(stmt, idx, v)
            case let v as Double: sqlite3_bind_double(stmt, idx, v)
            case let v as Optional<Double>:
                if let v { sqlite3_bind_double(stmt, idx, v) } else { sqlite3_bind_null(stmt, idx) }
            default: sqlite3_bind_null(stmt, idx)
            }
        }
        return stmt
    }

    private func execute(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw DatabasesRepositoryError.database(msg)
        }
    }

    private func readSchemaVersion() throws -> Int? {
        let exists = try rows("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'schema_meta';", []) { _ in true }
        guard !exists.isEmpty else { return nil }
        return try rows("SELECT version FROM schema_meta LIMIT 1;", []) { Int(sqlite3_column_int64($0, 0)) }.first
    }

    /// Copies the file aside before a migration or when refusing it. Backups
    /// are never deleted programmatically.
    static func backup(databaseURL: URL, reason: String) -> String? {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let target = databaseURL.deletingPathExtension().appendingPathExtension("\(reason).\(stamp).sqlite")
        do {
            try FileManager.default.copyItem(at: databaseURL, to: target)
            return target.path
        } catch {
            return nil
        }
    }
}
