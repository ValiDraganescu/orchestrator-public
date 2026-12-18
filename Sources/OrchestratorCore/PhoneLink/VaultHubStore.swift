import Foundation
import SQLite3

/// `<App Support>/<namespace>/phone-link.sqlite`: the Mac-held copy of the
/// vault the phone syncs against — only `EncryptedVaultEntry` rows (every
/// sensitive field encrypted by the device that wrote it) plus the KDF salt.
/// The Mac's own vault syncs into it in-process exactly like the phone does
/// over the link, so a phone change lands here even while the Mac's vault
/// is locked, and reaches the Mac's vault on its next unlock.
///
/// Rev semantics (server-wins by rev): one counter for the whole store;
/// every upsert / delete / salt change bumps it and stamps the row. A delete
/// of an id the store has never seen records a tombstone instead of failing,
/// so a device can always clear its pending delete. `set_salt` with
/// `base_rev` lifts the counter so a vault seeded from a device holding revs
/// from an earlier sync numbers every new row above them.
///
/// Same conventions as the other app databases: raw sqlite3, WAL, a
/// `schema_meta` version row, backup before a migration, refuse a database
/// from a newer build. The entry is a JSON blob; `rev` is a real column.
public actor VaultHubStore {
    /// v1: hub_meta + hub_entries. v2: + hub_attachments +
    /// hub_attachment_chunks (files on entries, sealed by the device that
    /// attached them; additive tables).
    public static let currentSchemaVersion = 2

    public static var defaultDatabaseURL: URL {
        Persistence.stateDirectory.appendingPathComponent("phone-link.sqlite")
    }

    public struct StoreError: Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    private let databaseURL: URL
    private var db: OpaquePointer?

    private static let schema = [
        "CREATE TABLE IF NOT EXISTS schema_meta (id INTEGER PRIMARY KEY CHECK (id = 1), version INTEGER NOT NULL);",
        "CREATE TABLE IF NOT EXISTS hub_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);",
        """
        CREATE TABLE IF NOT EXISTS hub_entries (
            id TEXT PRIMARY KEY,
            rev INTEGER NOT NULL,
            json TEXT NOT NULL
        );
        """,
        "CREATE INDEX IF NOT EXISTS hub_entries_rev ON hub_entries(rev);",
        """
        CREATE TABLE IF NOT EXISTS hub_attachments (
            id TEXT PRIMARY KEY,
            rev INTEGER NOT NULL DEFAULT 0,
            complete INTEGER NOT NULL DEFAULT 0,
            json TEXT NOT NULL
        );
        """,
        "CREATE INDEX IF NOT EXISTS hub_attachments_rev ON hub_attachments(rev);",
        """
        CREATE TABLE IF NOT EXISTS hub_attachment_chunks (
            id TEXT NOT NULL,
            idx INTEGER NOT NULL,
            data BLOB NOT NULL,
            PRIMARY KEY (id, idx)
        );
        """,
    ]

    public init(at databaseURL: URL = VaultHubStore.defaultDatabaseURL) throws {
        self.databaseURL = databaseURL
        try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed (rc=\(rc))"
            if let h = handle { sqlite3_close(h) }
            throw StoreError(message: msg)
        }
        sqlite3_busy_timeout(opened, 2_000)
        try Self.exec(opened, "PRAGMA journal_mode = WAL;")
        let onDisk = Self.schemaVersion(opened)
        if let v = onDisk, v > Self.currentSchemaVersion {
            _ = SQLiteBackup.backup(databaseURL: databaseURL, reason: "from-future-v\(v)")
            sqlite3_close(opened)
            throw StoreError(message: "phone-link.sqlite was written by a newer Orchestrator (schema v\(v))")
        }
        if let v = onDisk, v < Self.currentSchemaVersion {
            _ = SQLiteBackup.backup(databaseURL: databaseURL, reason: "pre-migrate-v\(v)-to-v\(Self.currentSchemaVersion)")
        }
        for sql in Self.schema { try Self.exec(opened, sql) }
        try Self.exec(opened, "INSERT INTO schema_meta (id, version) VALUES (1, \(Self.currentSchemaVersion)) ON CONFLICT(id) DO UPDATE SET version = excluded.version;")
        db = opened
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    // MARK: - Verbs

    public func list(sinceRev: Int64?) throws -> VaultListResult {
        let since = sinceRev ?? 0
        var entries: [EncryptedVaultEntry] = []
        try query("SELECT rev, json FROM hub_entries WHERE rev > ? ORDER BY rev ASC", [.int(since)]) { stmt in
            let rev = sqlite3_column_int64(stmt, 0)
            guard let text = sqlite3_column_text(stmt, 1),
                  var entry = try? JSONDecoder().decode(EncryptedVaultEntry.self, from: Data(String(cString: text).utf8)) else { return }
            entry.rev = rev
            entries.append(entry)
        }
        return VaultListResult(entries: entries, rev: try currentRev())
    }

    public func upsert(_ entry: EncryptedVaultEntry) throws -> VaultRevResult {
        guard !entry.id.isEmpty, !entry.titleEncrypted.isEmpty, !entry.passwordEncrypted.isEmpty else {
            throw LinkError(code: "invalid", message: "vault: id, title_encrypted and password_encrypted are required")
        }
        return try transaction {
            let rev = try bumpRev()
            var stored = entry
            stored.rev = rev
            if let existing = try fetch(entry.id), !existing.createdAt.isEmpty {
                stored.createdAt = existing.createdAt
            }
            try write(stored)
            return VaultRevResult(rev: rev, id: entry.id)
        }
    }

    public func delete(id: String, now: Date = Date()) throws -> VaultRevResult {
        guard !id.isEmpty else { throw LinkError(code: "invalid", message: "vault: id required") }
        return try transaction {
            let rev = try bumpRev()
            let stamp = ISO8601DateFormatter().string(from: now)
            var tombstone = try fetch(id) ?? EncryptedVaultEntry(
                id: id, titleEncrypted: "", passwordEncrypted: "", rev: rev, createdAt: stamp, updatedAt: stamp)
            tombstone.rev = rev
            tombstone.deletedAt = stamp
            tombstone.updatedAt = stamp
            try write(tombstone)
            return VaultRevResult(rev: rev, id: id)
        }
    }

    public func salt() throws -> VaultSaltResult {
        VaultSaltResult(salt: try meta("salt") ?? "", rev: try currentRev(), keyring: try keyring())
    }

    /// The published generation-2 key (`VaultKeyringInfo`), nil when none.
    public func keyring() throws -> VaultKeyringInfo? {
        guard let json = try meta("keyring"), !json.isEmpty else { return nil }
        return try? JSONDecoder().decode(VaultKeyringInfo.self, from: Data(json.utf8))
    }

    /// Set the salt and the published key (nil clears it). A change of key
    /// means every row is about to be re-sent under the new one, so the
    /// store is backed up first (never deleted, like every app backup).
    public func setSalt(_ salt: String, baseRev: Int64?, keyring: VaultKeyringInfo? = nil) throws -> VaultRevResult {
        if try self.keyring() != keyring {
            let from = try self.keyring()?.keyID ?? "gen1"
            _ = SQLiteBackup.backup(databaseURL: databaseURL, reason: "pre-vault-key-\(from)-to-\(keyring?.keyID ?? "gen1")")
        }
        return try transaction {
            if let baseRev, try currentRev() < baseRev {
                try setMeta("rev", String(baseRev))
            }
            try setMeta("salt", salt)
            if let keyring {
                let data = try JSONEncoder().encode(keyring)
                try setMeta("keyring", String(decoding: data, as: UTF8.self))
            } else {
                try setMeta("keyring", "")
            }
            return VaultRevResult(rev: try bumpRev())
        }
    }

    public func currentRev() throws -> Int64 {
        Int64(try meta("rev") ?? "0") ?? 0
    }

    // MARK: - Attachments

    /// Fully uploaded attachments (tombstones too) with `rev > since_rev`.
    public func attachmentList(sinceRev: Int64?) throws -> VaultAttachmentListResult {
        var out: [VaultAttachmentMeta] = []
        try query("SELECT rev, json FROM hub_attachments WHERE complete = 1 AND rev > ? ORDER BY rev ASC",
                  [.int(sinceRev ?? 0)]) { stmt in
            guard let text = sqlite3_column_text(stmt, 1),
                  var meta = try? JSONDecoder().decode(VaultAttachmentMeta.self, from: Data(String(cString: text).utf8)) else { return }
            meta.rev = sqlite3_column_int64(stmt, 0)
            out.append(meta)
        }
        return VaultAttachmentListResult(attachments: out, rev: try currentRev())
    }

    /// One chunk of an upload, in order. Chunk 0 (re)starts it; the last one
    /// completes it and mints the rev. A file already held whole answers with
    /// its rev; a deleted one is refused (`deleted`): a delete is final.
    public func attachmentPut(_ request: VaultAttachmentPutRequest) throws -> VaultAttachmentPutResult {
        let meta = request.meta
        guard !meta.id.isEmpty, !meta.entryID.isEmpty, meta.chunkCount >= 1,
              (0..<meta.chunkCount).contains(request.index),
              request.data.count <= VaultAttachmentMeta.chunkSize else {
            throw LinkError(code: "invalid", message: "vault: bad attachment chunk")
        }
        return try transaction {
            if let existing = try attachmentRow(meta.id) {
                if existing.meta.deleted {
                    throw LinkError(code: "deleted", message: "vault: attachment \(meta.id) was deleted")
                }
                if existing.complete { return VaultAttachmentPutResult(complete: true, rev: existing.rev) }
            }
            if request.index == 0 {
                try run("DELETE FROM hub_attachment_chunks WHERE id = ?", [.text(meta.id)])
                var pending = meta
                pending.rev = 0
                pending.deleted = false
                try writeAttachment(pending, complete: false)
            } else {
                guard try attachmentRow(meta.id) != nil,
                      try chunkCount(meta.id) == request.index else {
                    throw LinkError(code: "restart", message: "vault: attachment upload out of order, start again")
                }
            }
            try run("INSERT INTO hub_attachment_chunks (id, idx, data) VALUES (?, ?, ?)",
                    [.text(meta.id), .int(Int64(request.index)), .blob(request.data)])
            guard request.index == meta.chunkCount - 1 else {
                return VaultAttachmentPutResult(complete: false, rev: 0)
            }
            let rev = try bumpRev()
            var done = meta
            done.rev = rev
            done.deleted = false
            try writeAttachment(done, complete: true)
            return VaultAttachmentPutResult(complete: true, rev: rev)
        }
    }

    public func attachmentGet(id: String, index: Int) throws -> VaultAttachmentChunk {
        guard let row = try attachmentRow(id), row.complete, !row.meta.deleted else {
            throw LinkError(code: "not_found", message: "vault: no attachment \(id)")
        }
        var data: Data?
        try query("SELECT data FROM hub_attachment_chunks WHERE id = ? AND idx = ?", [.text(id), .int(Int64(index))]) { stmt in
            let count = Int(sqlite3_column_bytes(stmt, 0))
            data = count == 0 ? Data() : sqlite3_column_blob(stmt, 0).map { Data(bytes: $0, count: count) }
        }
        guard let data else { throw LinkError(code: "not_found", message: "vault: no chunk \(index) of \(id)") }
        return VaultAttachmentChunk(data: data)
    }

    /// Tombstone an attachment and drop its bytes. Unknown ids get a
    /// tombstone too, so a device's pending delete always clears.
    public func attachmentDelete(id: String) throws -> VaultRevResult {
        guard !id.isEmpty else { throw LinkError(code: "invalid", message: "vault: id required") }
        return try transaction {
            let rev = try bumpRev()
            var meta = try attachmentRow(id)?.meta ?? VaultAttachmentMeta(
                id: id, entryID: "", filenameEncrypted: "", mimeType: "", size: 0, sealedSize: 0, chunkCount: 0,
                createdAt: ISO8601DateFormatter().string(from: Date()))
            meta.rev = rev
            meta.deleted = true
            try run("DELETE FROM hub_attachment_chunks WHERE id = ?", [.text(id)])
            try writeAttachment(meta, complete: true)
            return VaultRevResult(rev: rev, id: id)
        }
    }

    private func attachmentRow(_ id: String) throws -> (meta: VaultAttachmentMeta, rev: Int64, complete: Bool)? {
        var found: (VaultAttachmentMeta, Int64, Bool)?
        try query("SELECT rev, complete, json FROM hub_attachments WHERE id = ?", [.text(id)]) { stmt in
            guard let text = sqlite3_column_text(stmt, 2),
                  let meta = try? JSONDecoder().decode(VaultAttachmentMeta.self, from: Data(String(cString: text).utf8)) else { return }
            found = (meta, sqlite3_column_int64(stmt, 0), sqlite3_column_int(stmt, 1) != 0)
        }
        return found
    }

    private func chunkCount(_ id: String) throws -> Int {
        var n = 0
        try query("SELECT COUNT(*) FROM hub_attachment_chunks WHERE id = ?", [.text(id)]) { stmt in
            n = Int(sqlite3_column_int64(stmt, 0))
        }
        return n
    }

    private func writeAttachment(_ meta: VaultAttachmentMeta, complete: Bool) throws {
        let json = String(decoding: try JSONEncoder().encode(meta), as: UTF8.self)
        try run("""
            INSERT INTO hub_attachments (id, rev, complete, json) VALUES (?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET rev = excluded.rev, complete = excluded.complete, json = excluded.json
            """, [.text(meta.id), .int(meta.rev), .int(complete ? 1 : 0), .text(json)])
    }

    // MARK: - Rows

    private func fetch(_ id: String) throws -> EncryptedVaultEntry? {
        var found: EncryptedVaultEntry?
        try query("SELECT json FROM hub_entries WHERE id = ?", [.text(id)]) { stmt in
            guard let text = sqlite3_column_text(stmt, 0) else { return }
            found = try? JSONDecoder().decode(EncryptedVaultEntry.self, from: Data(String(cString: text).utf8))
        }
        return found
    }

    private func write(_ entry: EncryptedVaultEntry) throws {
        let json = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        try run("INSERT INTO hub_entries (id, rev, json) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET rev = excluded.rev, json = excluded.json",
                [.text(entry.id), .int(entry.rev), .text(json)])
    }

    private func bumpRev() throws -> Int64 {
        let next = try currentRev() + 1
        try setMeta("rev", String(next))
        return next
    }

    private func meta(_ key: String) throws -> String? {
        var value: String?
        try query("SELECT value FROM hub_meta WHERE key = ?", [.text(key)]) { stmt in
            value = sqlite3_column_text(stmt, 0).map { String(cString: $0) }
        }
        return value
    }

    private func setMeta(_ key: String, _ value: String) throws {
        try run("INSERT INTO hub_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                [.text(key), .text(value)])
    }

    // MARK: - sqlite3

    private enum Bind { case text(String), int(Int64), blob(Data) }

    private var handle: OpaquePointer {
        get throws {
            guard let db else { throw StoreError(message: "phone-link.sqlite is closed") }
            return db
        }
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        let db = try handle
        try Self.exec(db, "BEGIN IMMEDIATE;")
        do {
            let value = try body()
            try Self.exec(db, "COMMIT;")
            return value
        } catch {
            try? Self.exec(db, "ROLLBACK;")
            throw error
        }
    }

    private func prepare(_ sql: String, _ binds: [Bind]) throws -> OpaquePointer {
        let db = try handle
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StoreError(message: String(cString: sqlite3_errmsg(db)))
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, bind) in binds.enumerated() {
            switch bind {
            case .text(let s): sqlite3_bind_text(stmt, Int32(i + 1), s, -1, transient)
            case .int(let n): sqlite3_bind_int64(stmt, Int32(i + 1), n)
            case .blob(let d):
                _ = d.withUnsafeBytes { sqlite3_bind_blob(stmt, Int32(i + 1), $0.baseAddress, Int32(d.count), transient) }
            }
        }
        return stmt
    }

    private func run(_ sql: String, _ binds: [Bind]) throws {
        let stmt = try prepare(sql, binds)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw StoreError(message: String(cString: sqlite3_errmsg(try handle)))
        }
    }

    private func query(_ sql: String, _ binds: [Bind], row: (OpaquePointer) throws -> Void) throws {
        let stmt = try prepare(sql, binds)
        defer { sqlite3_finalize(stmt) }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { try row(stmt); continue }
            if rc == SQLITE_DONE { return }
            throw StoreError(message: String(cString: sqlite3_errmsg(try handle)))
        }
    }

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &err) == SQLITE_OK else {
            let msg = err.map { String(cString: $0) } ?? "sqlite error"
            sqlite3_free(err)
            throw StoreError(message: msg)
        }
    }

    private static func schemaVersion(_ db: OpaquePointer) -> Int? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT version FROM schema_meta WHERE id = 1", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : nil
    }
}
