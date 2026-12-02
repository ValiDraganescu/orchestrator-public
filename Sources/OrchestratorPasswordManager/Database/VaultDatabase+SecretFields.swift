import Foundation
import SQLite3

/// Secret fields at rest. Password, TOTP secret and custom field values were
/// always sealed in `vault.sqlite`; notes were stored as plaintext until the
/// notes became a secret field. `sealPlaintextNotesIfNeeded` seals them in
/// place once per vault (backup first, one transaction, flag
/// `metadata.notes_sealed = 1` committed with the rows), at the first
/// unlock with the key in hand. A new vault is created with the flag set.
/// The wire already carried notes encrypted, so nothing re-syncs.
extension VaultDatabase {
    static let notesSealedFlag = "notes_sealed"

    func metadataValue(_ key: String) -> String? {
        var value: String?
        try? query("SELECT value FROM metadata WHERE key = ?;", [key]) { row in
            value = row["value"] as? String
        }
        return value
    }

    func setMetadataValue(_ key: String, _ value: String) throws {
        try run("INSERT OR REPLACE INTO metadata (key, value) VALUES (?, ?);", [key, value])
    }

    /// Seal every plaintext note in this vault, once. Returns how many.
    @discardableResult
    func sealPlaintextNotesIfNeeded() throws -> Int {
        guard let db, let key = encryptionKey else { return 0 }
        guard metadataValue(Self.notesSealedFlag) != "1" else { return 0 }

        var plain: [(id: String, notes: String)] = []
        try query("SELECT id, notes FROM entries WHERE notes IS NOT NULL AND notes != '';", []) { row in
            if let id = row["id"] as? String, let notes = row["notes"] as? String { plain.append((id, notes)) }
        }
        if !plain.isEmpty {
            _ = Self.backupVault(reason: "pre-seal-notes")
        }

        guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Couldn't start the notes encryption")
        }
        do {
            for row in plain {
                guard let sealed = Self.encryptField(row.notes, key: key) else {
                    throw VaultError.cryptoError("Couldn't encrypt the notes of \(row.id)")
                }
                try run("UPDATE entries SET notes = ? WHERE id = ?;", [sealed, row.id])
            }
            try setMetadataValue(Self.notesSealedFlag, "1")
            guard sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK else {
                throw VaultError.databaseError("Couldn't commit the notes encryption")
            }
        } catch {
            sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            throw error
        }
        return plain.count
    }
}
