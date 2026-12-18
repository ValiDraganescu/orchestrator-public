import CryptoKit
import Foundation
import OrchestratorCore
import SQLite3

/// What one run of SQL gave back.
public struct ArtifactResult: @unchecked Sendable {
    /// The last statement's columns that returned rows; empty for a write.
    public var columns: [String] = []
    /// Its rows, one dictionary per row (column → Int, Double, String, NSNull; a blob as base64).
    public var rows: [[String: Any]] = []
    /// More rows were there than the limit let through.
    public var truncated = false
    /// Rows the run inserted, updated or deleted.
    public var changes = 0
    public var lastInsertRowID: Int64 = 0

    /// As JSON: `{ columns, rows, truncated? }` for a read, `{ changes, last_insert_rowid }` for a write.
    public func json(write: Bool) -> [String: Any] {
        if write && columns.isEmpty {
            return ["changes": changes, "last_insert_rowid": lastInsertRowID]
        }
        var out: [String: Any] = ["columns": columns, "rows": rows, "count": rows.count]
        if truncated { out["truncated"] = true }
        if write { out["changes"] = changes; out["last_insert_rowid"] = lastInsertRowID }
        return out
    }
}

/// What a migration pass did.
public struct ArtifactMigrationReport: Sendable {
    public var applied: [String] = []
    /// Migrations already applied whose file changed since (they are never run again).
    public var editedAfterApplied: [String] = []
    /// The backup taken before the pass, when there was data to keep.
    public var backup: String?
}

/// One artifact's SQLite file. Two connections: a writer (named writes, an agent's
/// `artifact_exec`, migrations) and a reader opened read-only with `query_only` on, which
/// every read goes through, so a read can never change the data. Neither may `ATTACH` another
/// file. Not thread-safe: `ArtifactDataStore` runs each database on its own serial queue.
final class ArtifactDatabase {
    static let migrationsTable = "_orc_migrations"

    let url: URL
    private var writer: OpaquePointer?
    private var reader: OpaquePointer?
    /// The migrations known to be applied, read once per open.
    private var applied: [String: String]?

    init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        writer = try Self.open(url.path, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        try exec("PRAGMA journal_mode = WAL;", on: writer)
        try exec("PRAGMA foreign_keys = ON;", on: writer)
        sqlite3_set_authorizer(writer, { _, action, _, _, _, _ in
            action == SQLITE_ATTACH || action == SQLITE_DETACH ? SQLITE_DENY : SQLITE_OK
        }, nil)
        reader = try Self.open(url.path, flags: SQLITE_OPEN_READONLY)
        try exec("PRAGMA query_only = ON;", on: reader)
        // Reading a pragma is fine; setting one is not. A pragma with an argument
        // reaches the authorizer as `PRAGMA name = argument` (so does
        // `pragma_table_info('items')`), so only the ones that read are let
        // through with one; any other with a value (`query_only = OFF`) is refused.
        sqlite3_set_authorizer(reader, { _, action, name, value, _, _ in
            if action == SQLITE_ATTACH || action == SQLITE_DETACH { return SQLITE_DENY }
            guard action == SQLITE_PRAGMA, value != nil else { return SQLITE_OK }
            guard let name else { return SQLITE_DENY }
            return ArtifactDatabase.readingPragmas.contains(String(cString: name).lowercased()) ? SQLITE_OK : SQLITE_DENY
        }, nil)
    }

    /// Pragmas that only read, even when given an argument (a table or index name).
    static let readingPragmas: Set<String> = [
        "table_info", "table_xinfo", "table_list", "index_list", "index_info", "index_xinfo",
        "foreign_key_list", "foreign_key_check", "integrity_check", "quick_check",
    ]

    deinit {
        if let reader { sqlite3_close_v2(reader) }
        if let writer { sqlite3_close_v2(writer) }
    }

    private static func open(_ path: String, flags: Int32) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, flags | SQLITE_OPEN_NOMUTEX, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed (rc=\(rc))"
            if let handle { sqlite3_close_v2(handle) }
            throw ArtifactError.sql("the artifact's database could not be opened: \(message)")
        }
        sqlite3_busy_timeout(opened, 3_000)
        return opened
    }

    // MARK: - Running SQL

    /// Runs every statement of `sql` on the reader; the last one that returns rows is the result.
    func read(_ sql: String, params: Any?, maxRows: Int) throws -> ArtifactResult {
        do {
            return try run(sql, params: params, on: reader, maxRows: maxRows)
        } catch ArtifactError.sql(let message) where sqlite3_errcode(reader) & 0xff == SQLITE_READONLY {
            // SQLite says only "attempt to write a readonly database".
            throw ArtifactError.sql("this only reads, so the change was refused (\(message)). A page changes data with a query marked \"write\": true in queries.json; an agent with artifact_exec.")
        }
    }

    /// Runs `sql` on the writer in one transaction.
    func write(_ sql: String, params: Any?, maxRows: Int) throws -> ArtifactResult {
        try transaction { try run(sql, params: params, on: writer, maxRows: maxRows) }
    }

    /// Several writes in one transaction: all or none.
    func writeAll(_ steps: [(sql: String, params: Any?)], maxRows: Int) throws -> [ArtifactResult] {
        try transaction { try steps.map { try run($0.sql, params: $0.params, on: writer, maxRows: maxRows) } }
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE;", on: writer)
        do {
            let result = try body()
            try exec("COMMIT;", on: writer)
            return result
        } catch {
            _ = try? exec("ROLLBACK;", on: writer)
            throw error
        }
    }

    private func run(_ sql: String, params: Any?, on db: OpaquePointer?, maxRows: Int) throws -> ArtifactResult {
        guard let db else { throw ArtifactError.sql("the database is closed") }
        var result = ArtifactResult()
        let before = sqlite3_total_changes64(db)
        try sql.withCString { start in
            var tail: UnsafePointer<CChar>? = start
            while let current = tail, current.pointee != 0 {
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(db, current, -1, &statement, &tail) == SQLITE_OK else {
                    throw ArtifactError.sql(String(cString: sqlite3_errmsg(db)))
                }
                guard let statement else { continue }   // only whitespace or a comment was left
                defer { sqlite3_finalize(statement) }
                try Self.bind(params, to: statement)
                let count = Int(sqlite3_column_count(statement))
                let columns = (0..<count).map { String(cString: sqlite3_column_name(statement, Int32($0))) }
                var rows: [[String: Any]] = []
                var truncated = false
                stepping: while true {
                    switch sqlite3_step(statement) {
                    case SQLITE_ROW:
                        if rows.count >= maxRows {
                            truncated = true
                            // A read can stop here; a write must run to its end.
                            if sqlite3_stmt_readonly(statement) != 0 { break stepping }
                            continue
                        }
                        var row: [String: Any] = [:]
                        for index in 0..<count { row[columns[index]] = Self.value(statement, Int32(index)) }
                        rows.append(row)
                    case SQLITE_DONE:
                        break stepping
                    default:
                        throw ArtifactError.sql(String(cString: sqlite3_errmsg(db)))
                    }
                }
                if count > 0 {
                    result.columns = columns
                    result.rows = rows
                    result.truncated = truncated
                }
            }
        }
        result.changes = Int(sqlite3_total_changes64(db) - before)
        result.lastInsertRowID = sqlite3_last_insert_rowid(db)
        return result
    }

    @discardableResult
    private func exec(_ sql: String, on db: OpaquePointer?) throws -> Bool {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(error)
            throw ArtifactError.sql(message)
        }
        return true
    }

    // MARK: - Values

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// `params`: an object for named parameters (`:name`, `@name`, `$name`), an array for `?`.
    static func bind(_ params: Any?, to statement: OpaquePointer) throws {
        let count = sqlite3_bind_parameter_count(statement)
        guard count > 0 else { return }
        for index in 1...count {
            let name = sqlite3_bind_parameter_name(statement, index).map { String(cString: $0) }
            let value: Any?
            switch params {
            case let object as [String: Any]:
                guard let name else { throw ArtifactError.badArgument("the SQL has a `?` parameter: pass `params` as an array, or name it (:name)") }
                let key = String(name.dropFirst())
                guard let found = object[key] else { throw ArtifactError.badArgument("no value for parameter \(name) in `params`") }
                value = found
            case let array as [Any]:
                guard Int(index) <= array.count else {
                    throw ArtifactError.badArgument("the SQL has \(count) parameters; `params` has \(array.count) values")
                }
                value = array[Int(index) - 1]
            default:
                throw ArtifactError.badArgument("the SQL has parameters: pass `params` (an object for :name, an array for ?)")
            }
            try bind(value, at: index, to: statement)
        }
    }

    private static func bind(_ value: Any?, at index: Int32, to statement: OpaquePointer) throws {
        switch value {
        case nil, is NSNull:
            sqlite3_bind_null(statement, index)
        case let text as String:
            sqlite3_bind_text(statement, index, text, -1, transient)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                sqlite3_bind_int64(statement, index, number.boolValue ? 1 : 0)
            } else if CFNumberIsFloatType(number) {
                sqlite3_bind_double(statement, index, number.doubleValue)
            } else {
                sqlite3_bind_int64(statement, index, number.int64Value)
            }
        case let other?:
            // An array or object is stored as its JSON text (read it back with json_extract).
            guard JSONSerialization.isValidJSONObject(other),
                  let data = try? JSONSerialization.data(withJSONObject: other, options: [.sortedKeys]) else {
                throw ArtifactError.badArgument("a parameter value must be a string, number, boolean, null, array or object")
            }
            sqlite3_bind_text(statement, index, String(decoding: data, as: UTF8.self), -1, transient)
        }
    }

    private static func value(_ statement: OpaquePointer, _ index: Int32) -> Any {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER: return Int(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT: return sqlite3_column_double(statement, index)
        case SQLITE_TEXT: return sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
        case SQLITE_BLOB:
            let size = Int(sqlite3_column_bytes(statement, index))
            guard size > 0, let bytes = sqlite3_column_blob(statement, index) else { return "" }
            return Data(bytes: bytes, count: size).base64EncodedString()
        default: return NSNull()
        }
    }

    // MARK: - Migrations

    /// The `.sql` files of `migrations/`, in name order.
    static func migrationFiles(in artifact: URL) -> [String] {
        let folder = artifact.appendingPathComponent(ArtifactCatalog.migrationsFolder)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".sql") && !$0.hasPrefix(".") }.sorted()
    }

    /// Applies the migrations not applied yet, each in its own transaction, in name order.
    /// Stops at the first that fails (rolled back; it runs again on the next call). The database
    /// is copied aside first when it holds anything (`SQLiteBackup`, never deleted).
    @discardableResult
    func migrate(artifact: URL) throws -> ArtifactMigrationReport {
        let files = Self.migrationFiles(in: artifact)
        var report = ArtifactMigrationReport()
        if let known = applied, files.allSatisfy({ known[$0] != nil }) { return report }
        try exec("CREATE TABLE IF NOT EXISTS \(Self.migrationsTable) (name TEXT PRIMARY KEY, sha256 TEXT NOT NULL, applied_at TEXT NOT NULL DEFAULT (datetime('now')));", on: writer)
        var done: [String: String] = [:]
        for row in try run("SELECT name, sha256 FROM \(Self.migrationsTable)", params: nil, on: writer, maxRows: .max).rows {
            if let name = row["name"] as? String { done[name] = row["sha256"] as? String ?? "" }
        }
        let folder = artifact.appendingPathComponent(ArtifactCatalog.migrationsFolder)
        let pending = files.filter { done[$0] == nil }
        for name in files where done[name] != nil {
            if let text = try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8), Self.sha(text) != done[name] {
                report.editedAfterApplied.append(name)
            }
        }
        if !pending.isEmpty, try hasData(applied: done) {
            report.backup = SQLiteBackup.backup(databaseURL: url, reason: "pre-migration-\((pending[0] as NSString).deletingPathExtension)")
        }
        for name in pending {
            let text: String
            do { text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) } catch {
                throw ArtifactError.migrationFailed(file: name, message: "it can't be read (\(error.localizedDescription))")
            }
            do {
                try transaction {
                    try exec(text, on: writer)
                    _ = try run("INSERT INTO \(Self.migrationsTable) (name, sha256) VALUES (?, ?)", params: [name, Self.sha(text)],
                                on: writer, maxRows: 0)
                }
            } catch let error as ArtifactError {
                applied = done
                throw ArtifactError.migrationFailed(file: name, message: error.errorDescription ?? "\(error)")
            }
            done[name] = Self.sha(text)
            report.applied.append(name)
        }
        applied = done
        return report
    }

    /// Whether there is anything a migration could lose: a migration already ran, or a table exists.
    private func hasData(applied: [String: String]) throws -> Bool {
        if !applied.isEmpty { return true }
        let tables = try run("SELECT count(*) AS n FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name <> '\(Self.migrationsTable)'",
                             params: nil, on: writer, maxRows: 1)
        return (tables.rows.first?["n"] as? Int ?? 0) > 0
    }

    func migrationState(artifact: URL) throws -> [[String: Any]] {
        let rows = try run("SELECT name, applied_at FROM \(Self.migrationsTable) ORDER BY name", params: nil, on: reader, maxRows: .max).rows
        let applied = Dictionary(rows.compactMap { row in (row["name"] as? String).map { ($0, row["applied_at"] as? String ?? "") } },
                                 uniquingKeysWith: { first, _ in first })
        return Self.migrationFiles(in: artifact).map { name in
            var row: [String: Any] = ["file": name, "applied": applied[name] != nil]
            if let at = applied[name] { row["applied_at"] = at }
            return row
        }
    }

    private static func sha(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Schema

    /// Tables and views with their columns and row counts, and the indexes.
    func schema() throws -> [String: Any] {
        let objects = try run("""
            SELECT type, name, tbl_name, sql FROM sqlite_master
            WHERE name NOT LIKE 'sqlite_%' AND name <> '\(Self.migrationsTable)' ORDER BY type, name
            """, params: nil, on: reader, maxRows: .max).rows
        var tables: [[String: Any]] = []
        var indexes: [[String: Any]] = []
        for object in objects {
            guard let type = object["type"] as? String, let name = object["name"] as? String else { continue }
            if type == "index" {
                indexes.append(["name": name, "table": object["tbl_name"] as? String ?? "", "sql": object["sql"] as? String ?? ""])
                continue
            }
            guard type == "table" || type == "view" else { continue }
            let quoted = "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            let columns = try run("SELECT name, type, \"notnull\" AS not_null, dflt_value, pk FROM pragma_table_info(?)", params: [name],
                                  on: reader, maxRows: .max).rows
            var row: [String: Any] = [
                "name": name, "type": type,
                "columns": columns.map { column -> [String: Any] in
                    var out: [String: Any] = ["name": column["name"] as? String ?? "", "type": column["type"] as? String ?? ""]
                    if (column["not_null"] as? Int ?? 0) != 0 { out["not_null"] = true }
                    if (column["pk"] as? Int ?? 0) != 0 { out["primary_key"] = true }
                    if let value = column["dflt_value"] as? String { out["default"] = value }
                    return out
                },
            ]
            if type == "table", let count = try? run("SELECT count(*) AS n FROM \(quoted)", params: nil, on: reader, maxRows: 1).rows.first?["n"] {
                row["rows"] = count
            }
            tables.append(row)
        }
        return ["tables": tables, "indexes": indexes]
    }
}
