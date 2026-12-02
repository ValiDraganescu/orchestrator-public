import Foundation
import SQLite3

/// `<App Support>/<namespace>/xdrafts.sqlite` — one file for every project
/// (the extension is not project-scoped; a draft records the project it
/// came from). Same conventions as `PullRequestDatabase` and the Knowledge base:
/// raw sqlite3, WAL, a `schema_meta` version row, backup before any
/// migration, refuse a database from a newer build. The columns the lists
/// filter and sort on are real columns; the full `XDraft` is a JSON blob,
/// so a new optional field on the model is additive and never a migration.
/// `x_draft_tweets` indexes recorded tweet ids for the reply-box lookup.
public final class XDraftDatabase: @unchecked Sendable {
    /// v1: x_drafts + x_draft_tweets.
    public static let currentSchemaVersion = 1

    public static var defaultDatabaseURL: URL {
        Persistence.stateDirectory.appendingPathComponent("xdrafts.sqlite")
    }

    public let databaseURL: URL
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    private static let schema = [
        "CREATE TABLE IF NOT EXISTS schema_meta (id INTEGER PRIMARY KEY CHECK (id = 1), version INTEGER NOT NULL);",
        """
        CREATE TABLE IF NOT EXISTS x_drafts (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            title TEXT NOT NULL,
            status TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            created_by TEXT NOT NULL,
            project_id TEXT,
            json TEXT NOT NULL
        );
        """,
        "CREATE INDEX IF NOT EXISTS x_drafts_updated ON x_drafts(updated_at DESC);",
        """
        CREATE TABLE IF NOT EXISTS x_draft_tweets (
            tweet_id TEXT PRIMARY KEY,
            draft_id TEXT NOT NULL REFERENCES x_drafts(id) ON DELETE CASCADE,
            post_index INTEGER NOT NULL
        );
        """,
        "CREATE INDEX IF NOT EXISTS x_draft_tweets_draft ON x_draft_tweets(draft_id);",
    ]

    public init(at databaseURL: URL = XDraftDatabase.defaultDatabaseURL) throws {
        self.databaseURL = databaseURL
        try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed (rc=\(rc))"
            if let h = handle { sqlite3_close(h) }
            throw XDraftError.storage(msg)
        }
        db = opened
        sqlite3_busy_timeout(opened, 2_000)
        try execute("PRAGMA foreign_keys = ON;")
        try execute("PRAGMA journal_mode = WAL;")

        let onDisk = readSchemaVersion()
        if let v = onDisk, v > Self.currentSchemaVersion {
            _ = SQLiteBackup.backup(databaseURL: databaseURL, reason: "from-future-v\(v)")
            sqlite3_close(opened)
            db = nil
            throw XDraftError.storage("xdrafts.sqlite was written by a newer Orchestrator (schema v\(v))")
        }
        if let v = onDisk, v < Self.currentSchemaVersion {
            _ = SQLiteBackup.backup(databaseURL: databaseURL, reason: "pre-migrate-v\(v)-to-v\(Self.currentSchemaVersion)")
        }
        for sql in Self.schema { try execute(sql) }
        try execute("INSERT INTO schema_meta (id, version) VALUES (1, \(Self.currentSchemaVersion)) ON CONFLICT(id) DO UPDATE SET version = excluded.version;")
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    // MARK: - Reads

    public func all() -> [XDraft] {
        lock.lock(); defer { lock.unlock() }
        return query("SELECT json FROM x_drafts ORDER BY updated_at DESC;") { _ in }
    }

    public func get(_ id: String) -> XDraft? {
        lock.lock(); defer { lock.unlock() }
        return query("SELECT json FROM x_drafts WHERE id = ?1;") { s in self.bindText(s, 1, id) }.first
    }

    /// The draft (and post index) whose recorded tweet has this id.
    public func find(tweetID: String) -> (draft: XDraft, index: Int)? {
        lock.lock(); defer { lock.unlock() }
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT draft_id, post_index FROM x_draft_tweets WHERE tweet_id = ?1;", -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return nil }
        defer { sqlite3_finalize(s) }
        bindText(s, 1, tweetID)
        guard sqlite3_step(s) == SQLITE_ROW, let draftID = readText(s, 0) else { return nil }
        let index = Int(sqlite3_column_int(s, 1))
        guard let draft = get(draftID) else { return nil }
        return (draft, index)
    }

    // MARK: - Writes

    public func save(_ draft: XDraft) throws {
        lock.lock(); defer { lock.unlock() }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        let blob = String(decoding: try enc.encode(draft), as: UTF8.self)
        try transaction {
            try self.exec("""
                INSERT INTO x_drafts (id, kind, title, status, created_at, updated_at, created_by, project_id, json)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
                ON CONFLICT(id) DO UPDATE SET kind = excluded.kind, title = excluded.title, status = excluded.status,
                    updated_at = excluded.updated_at, created_by = excluded.created_by, project_id = excluded.project_id,
                    json = excluded.json;
                """) { s in
                self.bindText(s, 1, draft.id)
                self.bindText(s, 2, draft.kind.rawValue)
                self.bindText(s, 3, draft.title)
                self.bindText(s, 4, draft.status.rawValue)
                sqlite3_bind_double(s, 5, draft.createdAt.timeIntervalSince1970)
                sqlite3_bind_double(s, 6, draft.updatedAt.timeIntervalSince1970)
                self.bindText(s, 7, draft.createdBy.address)
                if let p = draft.createdBy.projectID { self.bindText(s, 8, p) } else { sqlite3_bind_null(s, 8) }
                self.bindText(s, 9, blob)
            }
            try self.exec("DELETE FROM x_draft_tweets WHERE draft_id = ?1;") { s in self.bindText(s, 1, draft.id) }
            for t in draft.posted {
                try self.exec("INSERT OR REPLACE INTO x_draft_tweets (tweet_id, draft_id, post_index) VALUES (?1, ?2, ?3);") { s in
                    self.bindText(s, 1, t.tweetID)
                    self.bindText(s, 2, draft.id)
                    sqlite3_bind_int(s, 3, Int32(t.index))
                }
            }
        }
    }

    public func delete(_ id: String) throws {
        lock.lock(); defer { lock.unlock() }
        try transaction {
            try self.exec("DELETE FROM x_drafts WHERE id = ?1;") { s in self.bindText(s, 1, id) }
        }
    }

    // MARK: - SQL helpers

    private func query(_ sql: String, bind: (OpaquePointer) -> Void) -> [XDraft] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return [] }
        defer { sqlite3_finalize(s) }
        bind(s)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        var out: [XDraft] = []
        while sqlite3_step(s) == SQLITE_ROW {
            guard let json = readText(s, 0), let d = try? dec.decode(XDraft.self, from: Data(json.utf8)) else { continue }
            out.append(d)
        }
        return out
    }

    private func readSchemaVersion() -> Int? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT version FROM schema_meta WHERE id = 1;", -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return nil }
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int(s, 0))
    }

    private func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE;")
        do {
            try body()
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    private func execute(_ sql: String) throws {
        guard let db else { throw XDraftError.storage("not open") }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw XDraftError.storage(msg)
        }
    }

    private func exec(_ sql: String, bind: (OpaquePointer) -> Void) throws {
        guard let db else { throw XDraftError.storage("not open") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw XDraftError.storage(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(s) }
        bind(s)
        guard sqlite3_step(s) == SQLITE_DONE else { throw XDraftError.storage(String(cString: sqlite3_errmsg(db))) }
    }

    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func bindText(_ s: OpaquePointer, _ idx: Int32, _ text: String) {
        sqlite3_bind_text(s, idx, text, -1, transient)
    }

    private func readText(_ s: OpaquePointer, _ col: Int32) -> String? {
        guard let p = sqlite3_column_text(s, col) else { return nil }
        return String(cString: p)
    }
}
