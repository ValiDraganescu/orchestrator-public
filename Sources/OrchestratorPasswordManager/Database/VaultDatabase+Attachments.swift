import CryptoKit
import Foundation
import SQLite3

/// Attachments: files on an entry, any number of them, stored in
/// `password_attachments` inside `vault.sqlite`.
///
/// Bytes are sealed with AES-256-GCM (CryptoKit: hardware-fast and
/// authenticated, so a tampered or truncated file fails to open instead of
/// decrypting to garbage) under a key derived from the **Vault key** with
/// HKDF, so the field cipher (CBC) and this one never share a key. Layout of
/// `encrypted_data` (a BLOB): `0x01` format byte + GCM combined
/// (nonce ‖ ciphertext ‖ tag). The file name is a normal encrypted field.
///
/// Attachments sync over the Phone link as their own objects (sealed bytes
/// and encrypted name go up verbatim, in chunks): `rev` / `pending_push`
/// work as on entries, and a delete is a tombstone (`deleted_at`, bytes
/// dropped) until the hub has it. The pull high-water mark is
/// `metadata.attachments_last_seen_rev`.
extension VaultDatabase {
    static let attachmentFormatV1: UInt8 = 0x01
    /// Largest single file accepted. Whole files are held in memory while
    /// sealing and opening, so this bounds RAM, not the count.
    /// 100 MB: the phone holds a whole file in memory too.
    public static let maxAttachmentBytes = 100 * 1024 * 1024

    static func attachmentKey(vaultKey: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: vaultKey),
            info: Data("orchestrator-vault-attachment-v1".utf8),
            outputByteCount: 32
        )
    }

    static func sealAttachment(_ data: Data, vaultKey: Data) throws -> Data {
        let box = try CryptoKit.AES.GCM.seal(data, using: attachmentKey(vaultKey: vaultKey))
        guard let combined = box.combined else {
            throw VaultError.cryptoError("Could not encrypt the attachment")
        }
        var out = Data([attachmentFormatV1])
        out.append(combined)
        return out
    }

    static func openAttachment(_ sealed: Data, vaultKey: Data) throws -> Data {
        guard sealed.first == attachmentFormatV1 else {
            throw VaultError.corruptedData("Unknown attachment format")
        }
        let box = try CryptoKit.AES.GCM.SealedBox(combined: sealed.dropFirst())
        return try CryptoKit.AES.GCM.open(box, using: attachmentKey(vaultKey: vaultKey))
    }

    // MARK: - Rows

    /// Metadata of every live attachment, grouped by entry id. Never reads
    /// the file bytes.
    func fetchAttachmentsByEntry() throws -> [String: [PasswordAttachment]] {
        guard let db else { throw VaultError.databaseError("Database not open") }
        let sql = """
            SELECT id, entry_id, filename, mime_type, size, created_at
            FROM password_attachments WHERE deleted_at IS NULL ORDER BY created_at;
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare attachment query")
        }
        defer { sqlite3_finalize(statement) }

        let formatter = ISO8601DateFormatter()
        var out: [String: [PasswordAttachment]] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            let row = extractRow(from: statement!)
            guard let id = row["id"] as? String, let entryId = row["entry_id"] as? String else { continue }
            let name = encryptionKey.flatMap { Self.decryptField(row["filename"] as? String, key: $0) } ?? "(locked)"
            let attachment = PasswordAttachment(
                id: id,
                entryId: entryId,
                filename: name,
                mimeType: row["mime_type"] as? String ?? "application/octet-stream",
                size: row["size"] as? Int ?? 0,
                createdAt: (row["created_at"] as? String).flatMap { formatter.date(from: $0) } ?? Date()
            )
            out[entryId, default: []].append(attachment)
        }
        return out
    }

    /// Insert one attachment whose bytes were already sealed
    /// (`sealAttachment`, done off the main thread by the caller).
    /// A new local file is `pendingPush` (rev 0); one pulled from the hub
    /// passes its rev and the encrypted name as the hub has it.
    func insertAttachment(_ attachment: PasswordAttachment, sealed: Data,
                          encryptedFilename: String? = nil, rev: Int64 = 0, pendingPush: Bool = true) throws {
        guard let db else { throw VaultError.databaseError("Database not open") }
        guard let key = encryptionKey else { throw VaultError.cryptoError("The vault is locked") }
        guard let encryptedName = encryptedFilename ?? Self.encryptField(attachment.filename, key: key) else {
            throw VaultError.cryptoError("Could not encrypt the attachment")
        }
        let sql = """
            INSERT OR REPLACE INTO password_attachments
            (id, entry_id, filename, mime_type, size, encrypted_data, created_at, modified_at, deleted_at, rev, pending_push)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, ?);
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare attachment insert")
        }
        defer { sqlite3_finalize(statement) }
        let stamp = ISO8601DateFormatter().string(from: attachment.createdAt)
        bindValue(attachment.id, to: statement!, at: 1)
        bindValue(attachment.entryId, to: statement!, at: 2)
        bindValue(encryptedName, to: statement!, at: 3)
        bindValue(attachment.mimeType, to: statement!, at: 4)
        bindValue(attachment.size, to: statement!, at: 5)
        bindValue(sealed, to: statement!, at: 6)
        bindValue(stamp, to: statement!, at: 7)
        bindValue(stamp, to: statement!, at: 8)
        bindValue(Int(rev), to: statement!, at: 9)
        bindValue(pendingPush ? 1 : 0, to: statement!, at: 10)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw VaultError.databaseError("Failed to save attachment: \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    /// The sealed bytes of one attachment (open with `openAttachment`).
    func sealedAttachmentData(id: String) throws -> Data {
        guard let db else { throw VaultError.databaseError("Database not open") }
        let sql = "SELECT encrypted_data FROM password_attachments WHERE id = ? AND deleted_at IS NULL;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare attachment read")
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, id, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let blob = sqlite3_column_blob(statement, 0) else {
            throw VaultError.corruptedData("Attachment not found")
        }
        return Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 0)))
    }

    /// Delete an attachment: the bytes go now; the row stays as a pending
    /// tombstone until the hub has the delete (`markAttachmentPushed`).
    func deleteAttachment(id: String) throws {
        try run("UPDATE password_attachments SET deleted_at = ?, modified_at = ?, encrypted_data = NULL, pending_push = 1 WHERE id = ?;",
                [Self.isoNow(), Self.isoNow(), id])
    }

    // MARK: - Sync bookkeeping

    /// A local attachment row as the sync loop needs it (no bytes).
    struct AttachmentSyncRow {
        let id: String
        let entryID: String
        let filenameEncrypted: String
        let mimeType: String
        let size: Int
        let createdAt: String
        let rev: Int64
        let pendingPush: Bool
        let deleted: Bool
    }

    func attachmentSyncRows(pendingOnly: Bool) throws -> [AttachmentSyncRow] {
        var rows: [AttachmentSyncRow] = []
        let sql = """
            SELECT id, entry_id, filename, mime_type, size, created_at, rev, pending_push, deleted_at
            FROM password_attachments \(pendingOnly ? "WHERE pending_push = 1" : "") ORDER BY created_at;
            """
        try query(sql, []) { row in
            guard let id = row["id"] as? String, let entryID = row["entry_id"] as? String else { return }
            rows.append(AttachmentSyncRow(
                id: id, entryID: entryID,
                filenameEncrypted: row["filename"] as? String ?? "",
                mimeType: row["mime_type"] as? String ?? "application/octet-stream",
                size: row["size"] as? Int ?? 0,
                createdAt: row["created_at"] as? String ?? Self.isoNow(),
                rev: Int64(row["rev"] as? Int ?? 0),
                pendingPush: (row["pending_push"] as? Int ?? 0) != 0,
                deleted: row["deleted_at"] != nil
            ))
        }
        return rows
    }

    func attachmentSyncRow(id: String) throws -> AttachmentSyncRow? {
        try attachmentSyncRows(pendingOnly: false).first { $0.id == id }
    }

    func markAttachmentPushed(id: String, rev: Int64) throws {
        try run("UPDATE password_attachments SET pending_push = 0, rev = ? WHERE id = ?;", [Int(rev), id])
    }

    /// Apply a hub tombstone: drop the bytes, keep the row as deleted.
    func applyAttachmentTombstone(id: String, rev: Int64) throws {
        try run("""
            UPDATE password_attachments SET deleted_at = COALESCE(deleted_at, ?), encrypted_data = NULL,
            pending_push = 0, rev = ? WHERE id = ?;
            """, [Self.isoNow(), Int(rev), id])
    }

    /// Forget a local attachment row outright (the hub refused it as deleted).
    func purgeAttachment(id: String) throws {
        try run("DELETE FROM password_attachments WHERE id = ?;", [id])
    }

    var attachmentsLastSeenRev: Int64 {
        var value: Int64 = 0
        try? query("SELECT value FROM metadata WHERE key = 'attachments_last_seen_rev';", []) { row in
            value = Int64(row["value"] as? String ?? "") ?? 0
        }
        return value
    }

    func setAttachmentsLastSeenRev(_ rev: Int64) throws {
        try run("INSERT OR REPLACE INTO metadata (key, value) VALUES ('attachments_last_seen_rev', ?);", [String(rev)])
    }

    // MARK: - sqlite helpers

    static func isoNow() -> String { ISO8601DateFormatter().string(from: Date()) }

    func run(_ sql: String, _ binds: [Any?]) throws {
        guard let db else { throw VaultError.databaseError("Database not open") }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare: \(String(cString: sqlite3_errmsg(db)))")
        }
        defer { sqlite3_finalize(statement) }
        for (i, value) in binds.enumerated() { bindValue(value, to: statement!, at: Int32(i + 1)) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw VaultError.databaseError("Attachment write failed: \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    func query(_ sql: String, _ binds: [Any?], row: ([String: Any]) -> Void) throws {
        guard let db else { throw VaultError.databaseError("Database not open") }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare: \(String(cString: sqlite3_errmsg(db)))")
        }
        defer { sqlite3_finalize(statement) }
        for (i, value) in binds.enumerated() { bindValue(value, to: statement!, at: Int32(i + 1)) }
        while sqlite3_step(statement) == SQLITE_ROW { row(extractRow(from: statement!)) }
    }
}
