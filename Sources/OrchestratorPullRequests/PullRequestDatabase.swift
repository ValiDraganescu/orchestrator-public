import Foundation
import SQLite3
import OrchestratorCore

// `<App Support>/pull-requests.sqlite` — reviews and findings for every
// project (ADR-0008: app-global store, rows scoped by `RootProject.id`).
// Same conventions as the Knowledge base: raw sqlite3, WAL, `schema_meta`
// version row, backup before a migration, refuse a from-future file, one
// recursive lock around every sqlite3_* call. Both tables are fully
// columnar — the UI filters on status / project / number and the handlers
// update single fields.

public enum PullRequestDatabaseError: Error, LocalizedError {
    case database(String)
    case fromFutureSchema(version: Int, backupPath: String?)

    public var errorDescription: String? {
        switch self {
        case .database(let msg): return "pull-requests.sqlite: \(msg)"
        case .fromFutureSchema(let v, _): return "pull-requests.sqlite was written by a newer Orchestrator (schema v\(v))"
        }
    }
}

public final class PullRequestDatabase: @unchecked Sendable {
    /// v1: `reviews` + `findings`.
    public static let currentSchemaVersion = 4

    public let databaseURL: URL
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    public init(at databaseURL: URL) throws {
        self.databaseURL = databaseURL
        try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed (rc=\(rc))"
            if let h = handle { sqlite3_close(h) }
            throw PullRequestDatabaseError.database(msg)
        }
        db = opened
        sqlite3_busy_timeout(opened, 2_000)
        try execute("PRAGMA foreign_keys = ON;")
        try execute("PRAGMA journal_mode = WAL;")

        let onDisk = try readSchemaVersion()
        if onDisk == nil {
            for sql in Schema.currentStatements { try execute(sql) }
            try writeSchemaVersion(Self.currentSchemaVersion)
        } else if let v = onDisk, v > Self.currentSchemaVersion {
            let backup = Self.backup(databaseURL: databaseURL, reason: "from-future-v\(v)")
            sqlite3_close(opened)
            db = nil
            throw PullRequestDatabaseError.fromFutureSchema(version: v, backupPath: backup)
        } else if let v = onDisk, v < Self.currentSchemaVersion {
            _ = Self.backup(databaseURL: databaseURL, reason: "pre-migrate-v\(v)-to-v\(Self.currentSchemaVersion)")
            try transaction { _ in
                for sql in Schema.currentStatements { try execute(sql) }
                for from in v..<Self.currentSchemaVersion {
                    for sql in Schema.migrations[from] ?? [] { try execute(sql) }
                }
            }
            try writeSchemaVersion(Self.currentSchemaVersion)
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    // MARK: Reviews

    /// Every review, newest first.
    public func reviews() -> [ReviewRecord] {
        lock.lock(); defer { lock.unlock() }
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let sql = "SELECT \(Schema.reviewColumns) FROM reviews ORDER BY created_at DESC;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return [] }
        defer { sqlite3_finalize(s) }
        var out: [ReviewRecord] = []
        while sqlite3_step(s) == SQLITE_ROW {
            if let r = readReview(s) { out.append(r) }
        }
        return out
    }

    public func upsertReview(_ r: ReviewRecord) throws {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { throw PullRequestDatabaseError.database("not open") }
        try transaction { db in
            let sql = """
                INSERT INTO reviews (\(Schema.reviewColumns))
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21, ?22, ?23, ?24, ?25, ?26, ?27, ?28)
                ON CONFLICT(id) DO UPDATE SET
                    project_id = excluded.project_id, host = excluded.host, owner = excluded.owner, repo = excluded.repo,
                    number = excluded.number, head_sha = excluded.head_sha, base_ref = excluded.base_ref, base_sha = excluded.base_sha,
                    worktree_path = excluded.worktree_path, branch = excluded.branch, session_id = excluded.session_id,
                    engine = excluded.engine, agent = excluded.agent, model = excluded.model, effort = excluded.effort,
                    suggested_verdict = excluded.suggested_verdict, verdict = excluded.verdict, summary = excluded.summary,
                    edited_summary = excluded.edited_summary, status = excluded.status, posted_review_id = excluded.posted_review_id,
                    posted_url = excluded.posted_url, posted_at = excluded.posted_at,
                    first_pass_finished_at = excluded.first_pass_finished_at, first_pass_started_at = excluded.first_pass_started_at, created_at = excluded.created_at,
                    updated_at = excluded.updated_at;
                """
            try exec(db: db, sql: sql) { s in
                bindText(s, 1, r.id)
                bindText(s, 2, r.projectID.uuidString)
                bindText(s, 3, r.remote.host)
                bindText(s, 4, r.remote.owner)
                bindText(s, 5, r.remote.repo)
                sqlite3_bind_int(s, 6, Int32(r.number))
                bindText(s, 7, r.headSHA)
                bindText(s, 8, r.baseRef)
                bindOptText(s, 9, r.baseSHA)
                bindOptText(s, 10, r.worktreePath)
                bindOptText(s, 11, r.branch)
                bindOptText(s, 12, r.sessionID?.uuidString)
                bindText(s, 13, r.engine.rawValue)
                bindOptText(s, 14, r.agent)
                bindOptText(s, 15, r.model)
                bindOptText(s, 16, r.effort)
                bindOptText(s, 17, r.suggestedVerdict?.rawValue)
                bindOptText(s, 18, r.verdict?.rawValue)
                bindText(s, 19, r.summary)
                bindOptText(s, 20, r.editedSummary)
                bindText(s, 21, r.status.rawValue)
                if let id = r.postedReviewID { sqlite3_bind_int64(s, 22, Int64(id)) } else { sqlite3_bind_null(s, 22) }
                bindOptText(s, 23, r.postedURL)
                if let d = r.postedAt { sqlite3_bind_double(s, 24, d.timeIntervalSince1970) } else { sqlite3_bind_null(s, 24) }
                if let d = r.firstPassFinishedAt { sqlite3_bind_double(s, 25, d.timeIntervalSince1970) } else { sqlite3_bind_null(s, 25) }
                sqlite3_bind_double(s, 26, r.firstPassStartedAt.timeIntervalSince1970)
                sqlite3_bind_double(s, 27, r.createdAt.timeIntervalSince1970)
                sqlite3_bind_double(s, 28, r.updatedAt.timeIntervalSince1970)
            }
        }
    }

    /// Delete a review and (cascade) its findings.
    public func deleteReview(id: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { throw PullRequestDatabaseError.database("not open") }
        try transaction { db in
            try exec(db: db, sql: "DELETE FROM reviews WHERE id = ?1;") { s in bindText(s, 1, id) }
        }
    }

    // MARK: Findings

    /// Every finding, grouped by review id, oldest first within a review.
    public func findings() -> [String: [Finding]] {
        lock.lock(); defer { lock.unlock() }
        guard let db else { return [:] }
        var stmt: OpaquePointer?
        let sql = "SELECT \(Schema.findingColumns) FROM findings ORDER BY created_at ASC;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return [:] }
        defer { sqlite3_finalize(s) }
        var out: [String: [Finding]] = [:]
        while sqlite3_step(s) == SQLITE_ROW {
            if let f = readFinding(s) { out[f.reviewID, default: []].append(f) }
        }
        return out
    }

    public func findings(reviewID: String) -> [Finding] {
        lock.lock(); defer { lock.unlock() }
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let sql = "SELECT \(Schema.findingColumns) FROM findings WHERE review_id = ?1 ORDER BY created_at ASC;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return [] }
        defer { sqlite3_finalize(s) }
        bindText(s, 1, reviewID)
        var out: [Finding] = []
        while sqlite3_step(s) == SQLITE_ROW {
            if let f = readFinding(s) { out.append(f) }
        }
        return out
    }

    public func upsertFinding(_ f: Finding) throws {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { throw PullRequestDatabaseError.database("not open") }
        try transaction { db in
            let sql = """
                INSERT INTO findings (\(Schema.findingColumns))
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)
                ON CONFLICT(id) DO UPDATE SET
                    review_id = excluded.review_id, severity = excluded.severity, title = excluded.title, path = excluded.path,
                    line = excluded.line, body = excluded.body, edited_body = excluded.edited_body, evidence = excluded.evidence,
                    origin = excluded.origin, included = excluded.included, created_at = excluded.created_at, updated_at = excluded.updated_at;
                """
            try exec(db: db, sql: sql) { s in
                bindText(s, 1, f.id)
                bindText(s, 2, f.reviewID)
                bindText(s, 3, f.severity.rawValue)
                bindText(s, 4, f.title)
                bindOptText(s, 5, f.path)
                if let l = f.line { sqlite3_bind_int(s, 6, Int32(l)) } else { sqlite3_bind_null(s, 6) }
                bindText(s, 7, f.body)
                bindOptText(s, 8, f.editedBody)
                bindOptText(s, 9, f.evidence)
                bindText(s, 10, f.origin.rawValue)
                sqlite3_bind_int(s, 11, f.included ? 1 : 0)
                sqlite3_bind_double(s, 12, f.createdAt.timeIntervalSince1970)
                sqlite3_bind_double(s, 13, f.updatedAt.timeIntervalSince1970)
            }
        }
    }

    public func deleteFinding(id: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { throw PullRequestDatabaseError.database("not open") }
        try transaction { db in
            try exec(db: db, sql: "DELETE FROM findings WHERE id = ?1;") { s in bindText(s, 1, id) }
        }
    }

    /// Every finding of one review (the review row stays).
    public func deleteFindings(reviewID: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { throw PullRequestDatabaseError.database("not open") }
        try transaction { db in
            try exec(db: db, sql: "DELETE FROM findings WHERE review_id = ?1;") { s in bindText(s, 1, reviewID) }
        }
    }

    // MARK: Row readers

    private func readReview(_ s: OpaquePointer) -> ReviewRecord? {
        guard let id = readText(s, 0),
              let projectID = readText(s, 1).flatMap(UUID.init(uuidString:)),
              let host = readText(s, 2), let owner = readText(s, 3), let repo = readText(s, 4) else { return nil }
        let engine = readText(s, 12).flatMap(AgentEngine.init(rawValue:)) ?? .claude
        let status = readText(s, 20).flatMap(ReviewStatus.init(rawValue:)) ?? .detached
        return ReviewRecord(
            id: id,
            projectID: projectID,
            remote: GitHubRemote(host: host, owner: owner, repo: repo),
            number: Int(sqlite3_column_int(s, 5)),
            headSHA: readText(s, 6) ?? "",
            baseRef: readText(s, 7) ?? "",
            baseSHA: readText(s, 8),
            worktreePath: readText(s, 9),
            branch: readText(s, 10),
            sessionID: readText(s, 11).flatMap(UUID.init(uuidString:)),
            engine: engine,
            agent: readText(s, 13),
            model: readText(s, 14),
            effort: readText(s, 15),
            suggestedVerdict: readText(s, 16).flatMap(ReviewVerdict.init(rawValue:)),
            verdict: readText(s, 17).flatMap(ReviewVerdict.init(rawValue:)),
            summary: readText(s, 18) ?? "",
            editedSummary: readText(s, 19),
            status: status,
            postedReviewID: sqlite3_column_type(s, 21) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 21)),
            postedURL: readText(s, 22),
            postedAt: sqlite3_column_type(s, 23) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(s, 23)),
            firstPassFinishedAt: sqlite3_column_type(s, 24) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(s, 24)),
            firstPassStartedAt: sqlite3_column_type(s, 25) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(s, 25)),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(s, 26)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(s, 27))
        )
    }

    private func readFinding(_ s: OpaquePointer) -> Finding? {
        guard let id = readText(s, 0), let reviewID = readText(s, 1),
              let severity = readText(s, 2).flatMap(FindingSeverity.init(rawValue:)) else { return nil }
        return Finding(
            id: id,
            reviewID: reviewID,
            severity: severity,
            title: readText(s, 3) ?? "",
            path: readText(s, 4),
            line: sqlite3_column_type(s, 5) == SQLITE_NULL ? nil : Int(sqlite3_column_int(s, 5)),
            body: readText(s, 6) ?? "",
            editedBody: readText(s, 7),
            evidence: readText(s, 8),
            origin: readText(s, 9).flatMap(FindingOrigin.init(rawValue:)) ?? .reviewer,
            included: sqlite3_column_int(s, 10) != 0,
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(s, 11)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(s, 12))
        )
    }

    // MARK: Plumbing

    private func readSchemaVersion() throws -> Int? {
        guard let db else { throw PullRequestDatabaseError.database("not open") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT version FROM schema_meta WHERE id = 1;", -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return nil }
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int(s, 0))
    }

    private func writeSchemaVersion(_ version: Int) throws {
        guard let db else { throw PullRequestDatabaseError.database("not open") }
        try exec(db: db, sql: "INSERT INTO schema_meta (id, version) VALUES (1, ?1) ON CONFLICT(id) DO UPDATE SET version = excluded.version;") { s in
            sqlite3_bind_int(s, 1, Int32(version))
        }
    }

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

    private func transaction(_ body: (OpaquePointer) throws -> Void) throws {
        guard let db else { throw PullRequestDatabaseError.database("not open") }
        try execute("BEGIN IMMEDIATE;")
        do {
            try body(db)
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    private func execute(_ sql: String) throws {
        guard let db else { throw PullRequestDatabaseError.database("not open") }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw PullRequestDatabaseError.database(msg)
        }
    }

    private func exec(db: OpaquePointer, sql: String, bind: (OpaquePointer) -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw PullRequestDatabaseError.database(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(s) }
        bind(s)
        guard sqlite3_step(s) == SQLITE_DONE else { throw PullRequestDatabaseError.database(String(cString: sqlite3_errmsg(db))) }
    }

    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func bindText(_ s: OpaquePointer, _ idx: Int32, _ text: String) {
        sqlite3_bind_text(s, idx, text, -1, transient)
    }

    private func bindOptText(_ s: OpaquePointer, _ idx: Int32, _ text: String?) {
        if let text { bindText(s, idx, text) } else { sqlite3_bind_null(s, idx) }
    }

    private func readText(_ s: OpaquePointer, _ col: Int32) -> String? {
        guard let p = sqlite3_column_text(s, col) else { return nil }
        return String(cString: p)
    }

    // MARK: Schema

    enum Schema {
        static let reviewColumns = "id, project_id, host, owner, repo, number, head_sha, base_ref, base_sha, worktree_path, branch, session_id, engine, agent, model, effort, suggested_verdict, verdict, summary, edited_summary, status, posted_review_id, posted_url, posted_at, first_pass_finished_at, first_pass_started_at, created_at, updated_at"

        /// Statements that take a database from version `key` to `key + 1`,
        /// run after `currentStatements` inside the migration transaction.
        /// v1 → v2: `reviews.first_pass_finished_at`. v2 → v3: `reviews.base_sha`.
        /// v3 → v4: `reviews.first_pass_started_at` (= `created_at` for existing rows).
        static let migrations: [Int: [String]] = [
            1: ["ALTER TABLE reviews ADD COLUMN first_pass_finished_at REAL;"],
            2: ["ALTER TABLE reviews ADD COLUMN base_sha TEXT;"],
            3: ["ALTER TABLE reviews ADD COLUMN first_pass_started_at REAL;",
                "UPDATE reviews SET first_pass_started_at = created_at WHERE first_pass_started_at IS NULL;"],
        ]
        static let findingColumns = "id, review_id, severity, title, path, line, body, edited_body, evidence, origin, included, created_at, updated_at"

        static let currentStatements: [String] = [
            """
            CREATE TABLE IF NOT EXISTS schema_meta (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                version INTEGER NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS reviews (
                id TEXT PRIMARY KEY,
                project_id TEXT NOT NULL,
                host TEXT NOT NULL,
                owner TEXT NOT NULL,
                repo TEXT NOT NULL,
                number INTEGER NOT NULL,
                head_sha TEXT NOT NULL,
                base_ref TEXT NOT NULL,
                base_sha TEXT,
                worktree_path TEXT,
                branch TEXT,
                session_id TEXT,
                engine TEXT NOT NULL DEFAULT 'claude',
                agent TEXT,
                model TEXT,
                effort TEXT,
                suggested_verdict TEXT,
                verdict TEXT,
                summary TEXT NOT NULL DEFAULT '',
                edited_summary TEXT,
                status TEXT NOT NULL,
                posted_review_id INTEGER,
                posted_url TEXT,
                posted_at REAL,
                first_pass_finished_at REAL,
                first_pass_started_at REAL,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );
            """,
            "CREATE INDEX IF NOT EXISTS reviews_project ON reviews(project_id, number);",
            """
            CREATE TABLE IF NOT EXISTS findings (
                id TEXT PRIMARY KEY,
                review_id TEXT NOT NULL REFERENCES reviews(id) ON DELETE CASCADE,
                severity TEXT NOT NULL,
                title TEXT NOT NULL,
                path TEXT,
                line INTEGER,
                body TEXT NOT NULL DEFAULT '',
                edited_body TEXT,
                evidence TEXT,
                origin TEXT NOT NULL,
                included INTEGER NOT NULL DEFAULT 1,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );
            """,
            "CREATE INDEX IF NOT EXISTS findings_review ON findings(review_id);",
        ]
    }
}
