import Foundation
#if canImport(OrchestratorCore)
import OrchestratorCore
#endif
import SQLite3

/// Switching a vault to another key (`VaultKeys`): every sealed value is
/// opened with the old keys and sealed again with the new ones, in one
/// SQLite transaction, then the header is swapped.
///
/// Two files have to change together (`vault.sqlite` and `header.json`), so
/// the switch goes:
/// 1. back up both (`backupVault`, never deleted);
/// 2. write the new header to `header.json.next`;
/// 3. re-seal every row and set `metadata.key_id` to the new key's id, one
///    transaction;
/// 4. rename `header.json.next` over `header.json`.
///
/// A crash between 3 and 4 is settled at the next open
/// (`settlePendingHeader`): the committed `key_id` says which header belongs
/// to the rows, and the other one is kept aside, not deleted.
///
/// The device that leads key changes (the Mac, `authority`) also gives every
/// live entry `pending_push` and re-adds every synced attachment under a new
/// id (the hub keeps an attachment's bytes immutable per id), so the hub gets
/// the whole vault again under the new key. A following device (the phone)
/// re-seals in place and re-pulls everything from the hub afterwards.
extension VaultDatabase {
    /// `metadata` key holding the id of the key the rows are sealed with
    /// ("" for generation 1).
    static let keyIDMetadataKey = "key_id"

    static var pendingHeaderURL: URL {
        vaultDirectory.appendingPathComponent("header.json.next")
    }

    struct RekeyReport: Equatable {
        /// Fields re-sealed (entry secrets, custom field values, file names).
        var fields = 0
        /// Attachments re-sealed in place.
        var attachments = 0
        /// Attachments re-added under a new id (the old one tombstoned).
        var attachmentsReplaced = 0
        /// Values the old keys couldn't open, left as they were. They were
        /// already unreadable; the backup still holds them.
        var unreadable = 0
    }

    /// Re-seal the whole vault from `from` to `target` and switch the header
    /// to `newHeader` (signed here with `hmacKey`). `from` must open every
    /// value: pass the old keys with their generation-1 key loaded.
    @discardableResult
    func rekey(from: VaultKeys, to target: VaultKeys, header newHeader: VaultHeader,
               hmacKey: Data, authority: Bool, reason: String) throws -> RekeyReport {
        guard let db else { throw VaultError.databaseError("Database not open") }
        try sealPlaintextNotesIfNeeded()

        let backups = Self.backupVault(reason: reason)
        guard backups.contains(where: { $0.hasSuffix(reason) && $0.contains("vault.sqlite") }) else {
            throw VaultError.databaseError("Couldn't back the vault up before changing its key; nothing was changed.")
        }

        let stamped = try Self.stamp(newHeader, hmacKey: hmacKey)
        try stamped.serialize().write(to: Self.pendingHeaderURL, options: .atomic)

        guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else {
            try? FileManager.default.removeItem(at: Self.pendingHeaderURL)
            throw VaultError.databaseError("Couldn't start the key change")
        }
        var report = RekeyReport()
        do {
            try resealEntries(from: from, to: target, report: &report)
            try resealCustomFields(from: from, to: target, report: &report)
            try resealAttachments(from: from, to: target, authority: authority, report: &report)
            if authority {
                try run("UPDATE entries SET pending_push = 1 WHERE deleted_at IS NULL;", [])
            } else {
                try setAttachmentsLastSeenRev(0)
            }
            try setMetadataValue(Self.keyIDMetadataKey, stamped.keyring?.id ?? "")
            guard sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK else {
                throw VaultError.databaseError("Couldn't commit the key change: \(String(cString: sqlite3_errmsg(db)))")
            }
        } catch {
            sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            try? FileManager.default.removeItem(at: Self.pendingHeaderURL)
            throw error
        }

        try Self.promotePendingHeader()
        adopt(keys: target, header: stamped, hmacKey: hmacKey)
        Log.info("VaultDatabase.rekey(\(reason)): gen\(from.generation.rawValue) → gen\(target.generation.rawValue) key \(stamped.keyring?.id ?? "gen1"): \(report)")
        return report
    }

    /// Give every live entry `pending_push`: the hub holds them under
    /// another key and needs them again.
    func markAllEntriesPending() throws {
        try run("UPDATE entries SET pending_push = 1 WHERE deleted_at IS NULL;", [])
    }

    // MARK: - Rows

    private func reseal(_ value: String?, from: VaultKeys, to target: VaultKeys, report: inout RekeyReport) -> String? {
        guard let value, !value.isEmpty else { return value }
        guard let plain = from.open(value), let sealed = target.seal(plain) else {
            report.unreadable += 1
            return value
        }
        report.fields += 1
        return sealed
    }

    private func resealEntries(from: VaultKeys, to target: VaultKeys, report: inout RekeyReport) throws {
        var rows: [(id: String, password: String?, notes: String?, totp: String?)] = []
        try query("SELECT id, password, notes, totp_secret FROM entries;", []) { row in
            guard let id = row["id"] as? String else { return }
            rows.append((id, row["password"] as? String, row["notes"] as? String, row["totp_secret"] as? String))
        }
        for row in rows {
            try run("UPDATE entries SET password = ?, notes = ?, totp_secret = ? WHERE id = ?;", [
                reseal(row.password, from: from, to: target, report: &report),
                reseal(row.notes, from: from, to: target, report: &report),
                reseal(row.totp, from: from, to: target, report: &report),
                row.id,
            ])
        }
    }

    private func resealCustomFields(from: VaultKeys, to target: VaultKeys, report: inout RekeyReport) throws {
        var rows: [(id: String, value: String?)] = []
        try query("SELECT id, field_value FROM custom_fields;", []) { row in
            guard let id = row["id"] as? String else { return }
            rows.append((id, row["field_value"] as? String))
        }
        for row in rows {
            try run("UPDATE custom_fields SET field_value = ? WHERE id = ?;",
                    [reseal(row.value, from: from, to: target, report: &report), row.id])
        }
    }

    private func resealAttachments(from: VaultKeys, to target: VaultKeys, authority: Bool,
                                   report: inout RekeyReport) throws {
        struct Row {
            let id, entryID: String
            let filename: String?
            let mimeType: String?
            let size: Int
            let createdAt: String?
            let rev: Int
            let pending: Bool
            let deleted: Bool
        }
        var rows: [Row] = []
        try query("""
            SELECT id, entry_id, filename, mime_type, size, created_at, rev, pending_push, deleted_at
            FROM password_attachments;
            """, []) { row in
            guard let id = row["id"] as? String else { return }
            rows.append(Row(
                id: id, entryID: row["entry_id"] as? String ?? "", filename: row["filename"] as? String,
                mimeType: row["mime_type"] as? String, size: row["size"] as? Int ?? 0,
                createdAt: row["created_at"] as? String, rev: row["rev"] as? Int ?? 0,
                pending: (row["pending_push"] as? Int ?? 0) != 0, deleted: row["deleted_at"] != nil))
        }
        for row in rows {
            let name = reseal(row.filename, from: from, to: target, report: &report)
            if row.deleted {
                try run("UPDATE password_attachments SET filename = ? WHERE id = ?;", [name, row.id])
                continue
            }
            var plain: Data
            do {
                plain = try from.openAttachment(try sealedAttachmentData(id: row.id))
            } catch {
                report.unreadable += 1
                try run("UPDATE password_attachments SET filename = ? WHERE id = ?;", [name, row.id])
                continue
            }
            let sealed = try target.sealAttachment(plain)
            plain.resetBytes(in: 0..<plain.count)
            // The hub already has this id's bytes and never replaces them:
            // the leading device re-adds the file under a new id and
            // tombstones the old one, so every device gets the new bytes.
            if authority && (row.rev > 0 || !row.pending) {
                let now = Self.isoNow()
                try run("""
                    INSERT INTO password_attachments
                    (id, entry_id, filename, mime_type, size, encrypted_data, created_at, modified_at, deleted_at, rev, pending_push)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, 0, 1);
                    """, [UUID().uuidString, row.entryID, name, row.mimeType, row.size, sealed,
                          row.createdAt ?? now, now])
                try run("""
                    UPDATE password_attachments SET deleted_at = ?, modified_at = ?, encrypted_data = NULL,
                    pending_push = 1 WHERE id = ?;
                    """, [now, now, row.id])
                report.attachmentsReplaced += 1
            } else {
                try run("UPDATE password_attachments SET filename = ?, encrypted_data = ? WHERE id = ?;",
                        [name, sealed, row.id])
                report.attachments += 1
            }
        }
    }

    // MARK: - Header swap

    /// Move `header.json.next` over `header.json` (one rename).
    static func promotePendingHeader() throws {
        guard rename(pendingHeaderURL.path, vaultURL.path) == 0 else {
            throw VaultError.databaseError(
                "The vault's rows were re-sealed but its header couldn't be replaced (errno \(errno)). "
                + "It will be finished at the next unlock.")
        }
    }

    /// Finish or set aside a key change that stopped between its commit and
    /// its header swap: `header.json.next` is the right header when its key
    /// id is the one the rows were committed with. The header that loses is
    /// renamed aside (`.abandoned-<stamp>`), never deleted.
    static func settlePendingHeader() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: pendingHeaderURL.path) else { return }
        let pending = try? VaultHeader.read(from: pendingHeaderURL)
        let current = try? VaultHeader.read(from: vaultURL)
        let committed = committedKeyID()
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        if let pending, let committed, committed == (pending.keyring?.id ?? ""),
           committed != (current?.keyring?.id ?? "") {
            let aside = vaultDirectory.appendingPathComponent("header.json.abandoned-\(stamp)")
            try? fm.copyItem(at: vaultURL, to: aside)
            try promotePendingHeader()
            Log.info("VaultDatabase: finished an interrupted key change (key \(committed.isEmpty ? "gen1" : committed))")
        } else {
            let aside = vaultDirectory.appendingPathComponent("header.json.next.abandoned-\(stamp)")
            try fm.moveItem(at: pendingHeaderURL, to: aside)
            Log.info("VaultDatabase: set aside an unfinished key change's header at \(aside.lastPathComponent)")
        }
    }

    /// `metadata.key_id` read straight from `vault.sqlite` (no key needed):
    /// "" for a vault that never changed key, nil when unreadable.
    private static func committedKeyID() -> String? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(sqliteURL.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            return nil
        }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT value FROM metadata WHERE key = ?;", -1, &statement, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, keyIDMetadataKey, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return "" }
        return String(cString: text)
    }
}
