import Foundation
import SQLite3
import OrchestratorCore

// `<App Support>/security.sqlite` — the CVE store, every scope's inventory and
// findings, field reports, feed cursors (spec §5; ADR-0008: app-global, rows
// scoped by `RootProject.id` where they belong to a project).
// Same conventions as `PullRequestDatabase`: raw sqlite3,
// WAL, `schema_meta` version row, backup before a migration, refuse a
// from-future file, one recursive lock around every sqlite3_* call. Backups
// are never deleted programmatically.
//
// Records, affected rows and feed state live here; inventory, findings,
// field reports, alerts and the watchlist are in `SecurityDatabase+Scopes`.

public enum SecurityDatabaseError: Error, LocalizedError {
    case database(String)
    case fromFutureSchema(version: Int, backupPath: String?)

    public var errorDescription: String? {
        switch self {
        case .database(let msg): return "security.sqlite: \(msg)"
        case .fromFutureSchema(let v, _): return "security.sqlite was written by a newer Orchestrator (schema v\(v))"
        }
    }
}

/// Where a feed left off (`feed_state`). `cursor` is the source's own token:
/// the last applied `fetchTime` for the CVE List, the KEV `catalogVersion`.
public struct FeedState: Hashable, Codable, Sendable {
    public var source: FeedSource
    public var cursor: String?
    public var etag: String?
    public var lastOKAt: Date?
    public var lastError: String?
    public var nextDueAt: Date?

    public init(source: FeedSource, cursor: String? = nil, etag: String? = nil, lastOKAt: Date? = nil,
                lastError: String? = nil, nextDueAt: Date? = nil) {
        self.source = source
        self.cursor = cursor
        self.etag = etag
        self.lastOKAt = lastOKAt
        self.lastError = lastError
        self.nextDueAt = nextDueAt
    }
}

/// One OSV / GHSA entry as stored (`advisories`): the matcher fetches them
/// only for advisories that hit an inventory.
public struct StoredAdvisory: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var aliases: [String]
    public var modifiedAt: Date?
    public var summary: String
    public var rawJSON: Data

    public init(id: String, aliases: [String] = [], modifiedAt: Date? = nil, summary: String = "", rawJSON: Data) {
        self.id = id
        self.aliases = aliases
        self.modifiedAt = modifiedAt
        self.summary = summary
        self.rawJSON = rawJSON
    }
}

/// An `affected` row with the CVE it belongs to.
public struct AffectedRow: Hashable, Codable, Sendable {
    public var cveID: String
    public var package: AffectedPackage
    public init(cveID: String, package: AffectedPackage) {
        self.cveID = cveID
        self.package = package
    }
}

/// Filters for `records(matching:)`; all optional, AND-ed.
public struct RecordQuery: Sendable {
    public var since: Date?
    public var kevOnly: Bool
    public var text: String?
    public var minimumSeverity: Severity?
    public var limit: Int
    public var offset: Int

    public init(since: Date? = nil, kevOnly: Bool = false, text: String? = nil, minimumSeverity: Severity? = nil,
                limit: Int = 200, offset: Int = 0) {
        self.since = since
        self.kevOnly = kevOnly
        self.text = text
        self.minimumSeverity = minimumSeverity
        self.limit = limit
        self.offset = offset
    }
}

public final class SecurityDatabase: @unchecked Sendable {
    /// v1: the spec §5 tables.
    public static let currentSchemaVersion = 5

    /// `<App Support>/<namespace>/security.sqlite`.
    public static var defaultURL: URL {
        Persistence.stateDirectory.appendingPathComponent("security.sqlite")
    }

    public let databaseURL: URL
    var db: OpaquePointer?
    let lock = NSRecursiveLock()
    private var transactionDepth = 0

    public init(at databaseURL: URL) throws {
        self.databaseURL = databaseURL
        try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed (rc=\(rc))"
            if let h = handle { sqlite3_close(h) }
            throw SecurityDatabaseError.database(msg)
        }
        db = opened
        sqlite3_busy_timeout(opened, 2_000)
        try execute("PRAGMA foreign_keys = ON;")
        try execute("PRAGMA journal_mode = WAL;")

        let onDisk = try readSchemaVersion()
        if onDisk == nil {
            try transaction {
                for sql in Schema.currentStatements { try execute(sql) }
                try writeSchemaVersion(Self.currentSchemaVersion)
            }
        } else if let v = onDisk, v > Self.currentSchemaVersion {
            let backup = Self.backup(databaseURL: databaseURL, reason: "from-future-v\(v)")
            sqlite3_close(opened)
            db = nil
            throw SecurityDatabaseError.fromFutureSchema(version: v, backupPath: backup)
        } else if let v = onDisk, v < Self.currentSchemaVersion {
            _ = Self.backup(databaseURL: databaseURL, reason: "pre-migrate-v\(v)-to-v\(Self.currentSchemaVersion)")
            try transaction {
                for sql in Schema.currentStatements { try execute(sql) }
                for from in v..<Self.currentSchemaVersion {
                    for sql in Schema.migrations[from] ?? [] {
                        // `CREATE TABLE IF NOT EXISTS` above already carries
                        // every column on a fresh table, so an ADD COLUMN
                        // migration is skipped when the column is there
                        // (a replayed version number must not fail).
                        if let (table, column) = Self.addedColumn(sql), hasColumn(table: table, column: column) { continue }
                        try execute(sql)
                    }
                }
                try writeSchemaVersion(Self.currentSchemaVersion)
            }
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    /// `ALTER TABLE t ADD COLUMN c …` → `(t, c)`.
    static func addedColumn(_ sql: String) -> (String, String)? {
        let words = sql.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == ";" }).map(String.init)
        guard words.count >= 6, words[0].uppercased() == "ALTER", words[1].uppercased() == "TABLE",
              words[3].uppercased() == "ADD", words[4].uppercased() == "COLUMN" else { return nil }
        return (words[2], words[5])
    }

    func hasColumn(table: String, column: String) -> Bool {
        query("PRAGMA table_info(\(table));", bind: { _ in }, read: { st in readText(st, 1) }).contains(column)
    }

    /// Runs `body` inside one transaction. Nested calls join the outer one
    /// (every public write already opens its own), so a feed can upsert a
    /// batch and move its cursor atomically.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { throw SecurityDatabaseError.database("not open") }
        if transactionDepth > 0 {
            transactionDepth += 1
            defer { transactionDepth -= 1 }
            return try body()
        }
        try execute("BEGIN IMMEDIATE;")
        transactionDepth = 1
        defer { transactionDepth = 0 }
        do {
            let out = try body()
            try execute("COMMIT;")
            return out
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    // MARK: Records

    /// Insert or update one record: the summary columns, the raw document
    /// (zlib) and its affected rows (the CVE's rows of the same `source`
    /// are replaced). KEV / EPSS / NVD columns are kept: the feeds own them.
    public func upsert(_ record: CVERecord, now: Date = Date()) throws {
        try transaction {
            let s = record.summary
            let sql = """
                INSERT INTO records (cve_id, state, assigner, published_at, updated_at, title, summary, severity, cvss_score, cvss_vector,
                    ssvc_exploitation, ssvc_automatable, solutions, workarounds, references_json, has_fix_signal, raw_json, seen_at, upserted_at)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?18)
                ON CONFLICT(cve_id) DO UPDATE SET
                    state = excluded.state, assigner = excluded.assigner, published_at = excluded.published_at,
                    updated_at = excluded.updated_at, title = excluded.title, summary = excluded.summary,
                    severity = excluded.severity, cvss_score = excluded.cvss_score, cvss_vector = excluded.cvss_vector,
                    ssvc_exploitation = excluded.ssvc_exploitation, ssvc_automatable = excluded.ssvc_automatable,
                    solutions = excluded.solutions, workarounds = excluded.workarounds, references_json = excluded.references_json,
                    has_fix_signal = excluded.has_fix_signal, raw_json = excluded.raw_json, upserted_at = excluded.upserted_at;
                """
            let compressed = try Self.compress(record.raw)
            try exec(sql) { st in
                bindText(st, 1, s.id)
                bindText(st, 2, s.state)
                bindOptText(st, 3, s.assigner)
                bindOptDate(st, 4, s.publishedAt)
                bindOptDate(st, 5, s.updatedAt)
                bindText(st, 6, s.title)
                bindText(st, 7, s.summary)
                if let sev = s.severity { sqlite3_bind_int(st, 8, Int32(sev.rawValue)) } else { sqlite3_bind_null(st, 8) }
                if let score = s.cvssScore { sqlite3_bind_double(st, 9, score) } else { sqlite3_bind_null(st, 9) }
                bindOptText(st, 10, s.cvssVector)
                bindOptText(st, 11, s.ssvcExploitation)
                bindOptText(st, 12, s.ssvcAutomatable)
                bindOptText(st, 13, s.solutions)
                bindOptText(st, 14, s.workarounds)
                bindText(st, 15, Self.encodeJSON(s.references))
                sqlite3_bind_int(st, 16, record.hasFixSignal ? 1 : 0)
                bindBlob(st, 17, compressed)
                sqlite3_bind_double(st, 18, now.timeIntervalSince1970)
            }
            try replaceAffected(cveID: s.id, rows: record.affected)
        }
    }

    /// Replace the CVE's affected rows of the given rows' sources (the
    /// matcher stores its `.osv` / `.ghsa` rows beside the CNA's).
    public func replaceAffected(cveID: String, rows: [AffectedPackage], sources: Set<AffectedPackage.Source>? = nil) throws {
        try transaction {
            let which = sources ?? Set(rows.map(\.source))
            for source in which {
                try exec("DELETE FROM affected WHERE cve_id = ?1 AND source = ?2;") { st in
                    bindText(st, 1, cveID)
                    bindText(st, 2, source.rawValue)
                }
            }
            // One row per distinct entry: the OSV path hands over an
            // advisory's entries once per inventory row it hit.
            var seen = Set<AffectedPackage>()
            for row in rows where which.contains(row.source) && seen.insert(row).inserted {
                try exec("""
                    INSERT INTO affected (cve_id, ecosystem, package, purl, vendor, product, versions_json, ranges_json, fixed_versions, source)
                    VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10);
                    """) { st in
                    bindText(st, 1, cveID)
                    bindOptText(st, 2, row.ecosystem?.rawValue)
                    bindOptText(st, 3, row.package)
                    bindOptText(st, 4, row.purl)
                    bindOptText(st, 5, row.vendor)
                    bindOptText(st, 6, row.product)
                    bindText(st, 7, Self.encodeJSON(row.versions))
                    bindText(st, 8, Self.encodeJSON(row.ranges))
                    bindText(st, 9, row.fixedVersions.joined(separator: ","))
                    bindText(st, 10, row.source.rawValue)
                }
            }
        }
    }

    public func summary(id: String) -> CVESummary? {
        summaries(ids: [id]).first
    }

    public func summaries(ids: [String]) -> [CVESummary] {
        guard !ids.isEmpty else { return [] }
        let marks = ids.indices.map { "?\($0 + 1)" }.joined(separator: ", ")
        return query("SELECT \(Schema.recordColumns) FROM records WHERE cve_id IN (\(marks));", bind: { st in
            for (i, id) in ids.enumerated() { bindText(st, Int32(i + 1), id) }
        }, read: readSummary)
    }

    /// Newest first (by `updated_at`, then `published_at`).
    public func records(matching q: RecordQuery) -> [CVESummary] {
        var clauses: [String] = []
        var binds: [(OpaquePointer) -> Void] = []
        var n: Int32 = 0
        func next() -> Int32 { n += 1; return n }
        if let since = q.since {
            let i = next()
            clauses.append("COALESCE(updated_at, published_at, seen_at) >= ?\(i)")
            binds.append { sqlite3_bind_double($0, i, since.timeIntervalSince1970) }
        }
        if q.kevOnly { clauses.append("kev_added_at IS NOT NULL") }
        if let sev = q.minimumSeverity {
            let i = next()
            clauses.append("severity >= ?\(i)")
            binds.append { sqlite3_bind_int($0, i, Int32(sev.rawValue)) }
        }
        if let text = q.text?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
            let i = next()
            clauses.append("(cve_id LIKE ?\(i) OR title LIKE ?\(i) OR summary LIKE ?\(i) OR cve_id IN (SELECT cve_id FROM affected WHERE package LIKE ?\(i) OR product LIKE ?\(i) OR vendor LIKE ?\(i)))")
            let pattern = "%" + text.replacingOccurrences(of: "%", with: "\\%") + "%"
            binds.append { self.bindText($0, i, pattern) }
        }
        let limitIdx = next()
        let offsetIdx = next()
        let whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let sql = "SELECT \(Schema.recordColumns) FROM records\(whereSQL) ORDER BY COALESCE(updated_at, published_at, seen_at) DESC, cve_id DESC LIMIT ?\(limitIdx) OFFSET ?\(offsetIdx);"
        return query(sql, bind: { st in
            for b in binds { b(st) }
            sqlite3_bind_int(st, limitIdx, Int32(max(0, q.limit)))
            sqlite3_bind_int(st, offsetIdx, Int32(max(0, q.offset)))
        }, read: readSummary)
    }

    public func recordCount() -> Int {
        query("SELECT COUNT(*) FROM records;", bind: { _ in }) { st in Int(sqlite3_column_int64(st, 0)) }.first ?? 0
    }

    /// The raw document, decompressed.
    public func rawRecord(id: String) -> Data? {
        query("SELECT raw_json FROM records WHERE cve_id = ?1;", bind: { st in bindText(st, 1, id) }) { st -> Data? in
            readBlob(st, 0).flatMap { try? Self.decompress($0) }
        }.first ?? nil
    }

    /// `records.has_fix_signal`.
    public func hasFixSignal(id: String) -> Bool? {
        query("SELECT has_fix_signal FROM records WHERE cve_id = ?1;", bind: { st in bindText(st, 1, id) }) { st in
            sqlite3_column_int(st, 0) != 0
        }.first
    }

    // MARK: Affected

    /// Rows whose `package` or `product` is one of `names` (case-insensitive),
    /// in the given ecosystem (or any when nil, including rows with none).
    public func affected(packageNames names: [String], ecosystem: Ecosystem? = nil) -> [AffectedRow] {
        guard !names.isEmpty else { return [] }
        let lowered = names.map { $0.lowercased() }
        let marks = lowered.indices.map { "?\($0 + 1)" }.joined(separator: ", ")
        var sql = "SELECT \(Schema.affectedColumns) FROM affected WHERE (lower(package) IN (\(marks)) OR lower(product) IN (\(marks)))"
        if ecosystem != nil { sql += " AND ecosystem = ?\(lowered.count + 1)" }
        sql += " ORDER BY cve_id;"
        return query(sql, bind: { st in
            for (i, name) in lowered.enumerated() { bindText(st, Int32(i + 1), name) }
            if let eco = ecosystem { bindText(st, Int32(lowered.count + 1), eco.rawValue) }
        }, read: readAffectedRow)
    }

    public func affected(cveIDs: [String]) -> [AffectedRow] {
        guard !cveIDs.isEmpty else { return [] }
        let marks = cveIDs.indices.map { "?\($0 + 1)" }.joined(separator: ", ")
        return query("SELECT \(Schema.affectedColumns) FROM affected WHERE cve_id IN (\(marks)) ORDER BY cve_id;", bind: { st in
            for (i, id) in cveIDs.enumerated() { bindText(st, Int32(i + 1), id) }
        }, read: readAffectedRow)
    }

    /// Every affected row of the CVEs upserted at or after `date` (the
    /// matcher's fast path over a feed pass).
    public func affected(upsertedSince date: Date) -> [AffectedRow] {
        query("SELECT \(Schema.affectedColumns) FROM affected WHERE cve_id IN (SELECT cve_id FROM records WHERE upserted_at >= ?1) ORDER BY cve_id;",
              bind: { st in sqlite3_bind_double(st, 1, date.timeIntervalSince1970) }, read: readAffectedRow)
    }

    // MARK: KEV / EPSS / NVD columns

    public func markKEV(cveID: String, addedAt: Date, dueAt: Date?, ransomware: Bool) throws {
        try transaction {
            try exec("UPDATE records SET kev_added_at = ?2, kev_due_at = ?3, kev_ransomware = ?4 WHERE cve_id = ?1;") { st in
                bindText(st, 1, cveID)
                sqlite3_bind_double(st, 2, addedAt.timeIntervalSince1970)
                bindOptDate(st, 3, dueAt)
                sqlite3_bind_int(st, 4, ransomware ? 1 : 0)
            }
        }
    }

    public func kevCVEIDs() -> Set<String> {
        Set(query("SELECT cve_id FROM records WHERE kev_added_at IS NOT NULL;", bind: { _ in }) { st in readText(st, 0) ?? "" })
    }

    public func setEPSS(cveID: String, epss: Double, percentile: Double) throws {
        try transaction {
            try exec("UPDATE records SET epss = ?2, epss_percentile = ?3 WHERE cve_id = ?1;") { st in
                bindText(st, 1, cveID)
                sqlite3_bind_double(st, 2, epss)
                sqlite3_bind_double(st, 3, percentile)
            }
        }
    }

    /// NVD's score for a record nobody else scored (spec §5: CNA → ADP → NVD).
    public func setCVSS(cveID: String, score: Double, vector: String?, onlyIfMissing: Bool = true) throws {
        try transaction {
            let guardSQL = onlyIfMissing ? " AND cvss_score IS NULL" : ""
            try exec("UPDATE records SET cvss_score = ?2, cvss_vector = ?3, severity = ?4 WHERE cve_id = ?1\(guardSQL);") { st in
                bindText(st, 1, cveID)
                sqlite3_bind_double(st, 2, score)
                bindOptText(st, 3, vector)
                sqlite3_bind_int(st, 4, Int32(Severity(cvss: score).rawValue))
            }
        }
    }

    public func nvdCheckedAt(cveID: String) -> Date? {
        query("SELECT nvd_checked_at FROM records WHERE cve_id = ?1;", bind: { st in bindText(st, 1, cveID) }) { st in
            readOptDate(st, 0)
        }.first ?? nil
    }

    public func markNVDChecked(cveID: String, at date: Date = Date()) throws {
        try transaction {
            try exec("UPDATE records SET nvd_checked_at = ?2 WHERE cve_id = ?1;") { st in
                bindText(st, 1, cveID)
                sqlite3_bind_double(st, 2, date.timeIntervalSince1970)
            }
        }
    }

    // MARK: Advisories

    public func upsertAdvisory(_ a: StoredAdvisory) throws {
        try transaction {
            try exec("""
                INSERT INTO advisories (id, aliases, modified_at, summary, raw_json) VALUES (?1, ?2, ?3, ?4, ?5)
                ON CONFLICT(id) DO UPDATE SET aliases = excluded.aliases, modified_at = excluded.modified_at,
                    summary = excluded.summary, raw_json = excluded.raw_json;
                """) { st in
                bindText(st, 1, a.id)
                bindText(st, 2, a.aliases.joined(separator: ","))
                bindOptDate(st, 3, a.modifiedAt)
                bindText(st, 4, a.summary)
                bindBlob(st, 5, try Self.compress(a.rawJSON))
            }
        }
    }

    public func advisory(id: String) -> StoredAdvisory? {
        query("SELECT id, aliases, modified_at, summary, raw_json FROM advisories WHERE id = ?1;", bind: { st in bindText(st, 1, id) }) { st -> StoredAdvisory? in
            guard let id = readText(st, 0) else { return nil }
            let aliases = (readText(st, 1) ?? "").split(separator: ",").map(String.init)
            let raw = readBlob(st, 4).flatMap { try? Self.decompress($0) } ?? Data()
            return StoredAdvisory(id: id, aliases: aliases, modifiedAt: readOptDate(st, 2), summary: readText(st, 3) ?? "", rawJSON: raw)
        }.first ?? nil
    }

    // MARK: Feed state

    public func feedState(_ source: FeedSource) -> FeedState? {
        query("SELECT source, cursor, etag, last_ok_at, last_error, next_due_at FROM feed_state WHERE source = ?1;", bind: { st in
            bindText(st, 1, source.rawValue)
        }) { st -> FeedState? in
            guard let raw = readText(st, 0), let source = FeedSource(rawValue: raw) else { return nil }
            return FeedState(source: source, cursor: readText(st, 1), etag: readText(st, 2), lastOKAt: readOptDate(st, 3),
                             lastError: readText(st, 4), nextDueAt: readOptDate(st, 5))
        }.first ?? nil
    }

    public func putFeedState(_ state: FeedState) throws {
        try transaction {
            try exec("""
                INSERT INTO feed_state (source, cursor, etag, last_ok_at, last_error, next_due_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                ON CONFLICT(source) DO UPDATE SET cursor = excluded.cursor, etag = excluded.etag, last_ok_at = excluded.last_ok_at,
                    last_error = excluded.last_error, next_due_at = excluded.next_due_at;
                """) { st in
                bindText(st, 1, state.source.rawValue)
                bindOptText(st, 2, state.cursor)
                bindOptText(st, 3, state.etag)
                bindOptDate(st, 4, state.lastOKAt)
                bindOptText(st, 5, state.lastError)
                bindOptDate(st, 6, state.nextDueAt)
            }
        }
    }

    // MARK: Row readers

    func readSummary(_ st: OpaquePointer) -> CVESummary? {
        guard let id = readText(st, 0) else { return nil }
        let references = readText(st, 14).flatMap { Self.decodeJSON([String].self, $0) } ?? []
        return CVESummary(
            id: id,
            state: readText(st, 1) ?? "PUBLISHED",
            assigner: readText(st, 2),
            publishedAt: readOptDate(st, 3),
            updatedAt: readOptDate(st, 4),
            title: readText(st, 5) ?? "",
            summary: readText(st, 6) ?? "",
            cvssScore: readOptDouble(st, 8),
            cvssVector: readText(st, 9),
            severity: sqlite3_column_type(st, 7) == SQLITE_NULL ? nil : Severity(rawValue: Int(sqlite3_column_int(st, 7))),
            ssvcExploitation: readText(st, 10),
            ssvcAutomatable: readText(st, 11),
            kevAddedAt: readOptDate(st, 15),
            kevDueAt: readOptDate(st, 16),
            kevRansomware: sqlite3_column_int(st, 17) != 0,
            epss: readOptDouble(st, 18),
            epssPercentile: readOptDouble(st, 19),
            solutions: readText(st, 12),
            workarounds: readText(st, 13),
            references: references,
            seenAt: readOptDate(st, 20)
        )
    }

    func readAffectedRow(_ st: OpaquePointer) -> AffectedRow? {
        guard let cveID = readText(st, 0), let source = readText(st, 9).flatMap(AffectedPackage.Source.init(rawValue:)) else { return nil }
        let fixed = (readText(st, 8) ?? "").split(separator: ",").map(String.init)
        return AffectedRow(cveID: cveID, package: AffectedPackage(
            ecosystem: readText(st, 1).map(Ecosystem.init(rawValue:)),
            package: readText(st, 2),
            purl: readText(st, 3),
            vendor: readText(st, 4),
            product: readText(st, 5),
            versions: readText(st, 6).flatMap { Self.decodeJSON([String].self, $0) } ?? [],
            ranges: readText(st, 7).flatMap { Self.decodeJSON([VersionRangeSpec].self, $0) } ?? [],
            fixedVersions: fixed,
            source: source
        ))
    }

    // MARK: Plumbing

    func query<T>(_ sql: String, bind: (OpaquePointer) -> Void, read: (OpaquePointer) -> T?) -> [T] {
        lock.lock(); defer { lock.unlock() }
        guard let db else { return [] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            Log.info("security.sqlite: prepare failed: \(String(cString: sqlite3_errmsg(db))) — \(sql.prefix(120))")
            return []
        }
        defer { sqlite3_finalize(s) }
        bind(s)
        var out: [T] = []
        while sqlite3_step(s) == SQLITE_ROW {
            if let row = read(s) { out.append(row) }
        }
        return out
    }

    func execute(_ sql: String) throws {
        guard let db else { throw SecurityDatabaseError.database("not open") }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw SecurityDatabaseError.database(msg)
        }
    }

    func exec(_ sql: String, bind: (OpaquePointer) throws -> Void) throws {
        guard let db else { throw SecurityDatabaseError.database("not open") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw SecurityDatabaseError.database(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(s) }
        try bind(s)
        guard sqlite3_step(s) == SQLITE_DONE else { throw SecurityDatabaseError.database(String(cString: sqlite3_errmsg(db))) }
    }

    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    func bindText(_ s: OpaquePointer, _ idx: Int32, _ text: String) {
        sqlite3_bind_text(s, idx, text, -1, transient)
    }

    func bindOptText(_ s: OpaquePointer, _ idx: Int32, _ text: String?) {
        if let text { bindText(s, idx, text) } else { sqlite3_bind_null(s, idx) }
    }

    func bindOptDate(_ s: OpaquePointer, _ idx: Int32, _ date: Date?) {
        if let date { sqlite3_bind_double(s, idx, date.timeIntervalSince1970) } else { sqlite3_bind_null(s, idx) }
    }

    func bindBlob(_ s: OpaquePointer, _ idx: Int32, _ data: Data) {
        data.withUnsafeBytes { buf in
            _ = sqlite3_bind_blob(s, idx, buf.baseAddress, Int32(buf.count), transient)
        }
    }

    func readText(_ s: OpaquePointer, _ col: Int32) -> String? {
        guard let p = sqlite3_column_text(s, col) else { return nil }
        return String(cString: p)
    }

    func readOptDate(_ s: OpaquePointer, _ col: Int32) -> Date? {
        sqlite3_column_type(s, col) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(s, col))
    }

    func readOptDouble(_ s: OpaquePointer, _ col: Int32) -> Double? {
        sqlite3_column_type(s, col) == SQLITE_NULL ? nil : sqlite3_column_double(s, col)
    }

    func readBlob(_ s: OpaquePointer, _ col: Int32) -> Data? {
        guard let p = sqlite3_column_blob(s, col) else { return nil }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(s, col)))
    }

    static func encodeJSON<T: Encodable>(_ value: T) -> String {
        (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    static func decodeJSON<T: Decodable>(_ type: T.Type, _ text: String) -> T? {
        try? JSONDecoder().decode(type, from: Data(text.utf8))
    }

    static func compress(_ data: Data) throws -> Data {
        try (data as NSData).compressed(using: .zlib) as Data
    }

    static func decompress(_ data: Data) throws -> Data {
        try (data as NSData).decompressed(using: .zlib) as Data
    }

    private func readSchemaVersion() throws -> Int? {
        guard let db else { throw SecurityDatabaseError.database("not open") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT version FROM schema_meta WHERE id = 1;", -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return nil }
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int(s, 0))
    }

    private func writeSchemaVersion(_ version: Int) throws {
        try exec("INSERT INTO schema_meta (id, version) VALUES (1, ?1) ON CONFLICT(id) DO UPDATE SET version = excluded.version;") { s in
            sqlite3_bind_int(s, 1, Int32(version))
        }
    }

    /// Copies the database (and its WAL / SHM) beside itself; the copy is
    /// never removed by code.
    static func backup(databaseURL: URL, reason: String) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: databaseURL.path) else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate, .withTime]
        let stamp = f.string(from: Date()).replacingOccurrences(of: ":", with: "")
        let safe = reason.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "-", options: .regularExpression)
        var main: String?
        for suffix in ["", "-wal", "-shm"] {
            let src = URL(fileURLWithPath: databaseURL.path + suffix)
            guard fm.fileExists(atPath: src.path) else { continue }
            let dst = databaseURL.deletingLastPathComponent()
                .appendingPathComponent("\(databaseURL.lastPathComponent)\(suffix).backup-\(stamp)-\(safe)")
            try? fm.copyItem(at: src, to: dst)
            if suffix.isEmpty { main = dst.path }
        }
        return main
    }
}
