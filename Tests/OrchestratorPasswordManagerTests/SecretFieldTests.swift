import XCTest
import SQLite3
import OrchestratorCore
@testable import OrchestratorPasswordManager

/// Secret fields (password, TOTP secret, notes, custom values) stay sealed
/// in memory after unlock and are decrypted only on demand.
final class SecretFieldTests: XCTestCase {
    private let password = "secret-fields-pw"
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("secret-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        VaultDatabase.testVaultDirectoryOverride = dir
    }

    override func tearDown() async throws {
        VaultDatabase.testVaultDirectoryOverride = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func seededVault(_ build: (VaultDatabase, Data) throws -> Void) async throws {
        let db = VaultDatabase()
        try await db.create(password: password)
        try build(db, try XCTUnwrap(db.encryptionKey))
        db.close()
    }

    @MainActor
    func testUnlockKeepsSecretsSealedAndRevealDecryptsOnDemand() async throws {
        try await seededVault { db, key in
            let e = PasswordEntry(id: "e1", title: "Bank", username: "me",
                                  passwordSealed: VaultDatabase.encryptField("hunter2-long-pass", key: key),
                                  notesSealed: VaultDatabase.encryptField("recovery: 1234-5678", key: key),
                                  totpSecretSealed: VaultDatabase.encryptField("JBSWY3DPEHPK3PXP", key: key))
            try db.saveEntry(e)
            try db.saveCustomField(CustomField(entryId: "e1", key: "PIN",
                                               sealedValue: VaultDatabase.encryptField("4321", key: key) ?? "", isProtected: true))
        }
        let vm = PasswordManagerViewModel()
        try await vm.unlock(password: password, offerTouchID: false)
        let entry = try XCTUnwrap(vm.allEntries.first)

        // In memory after unlock: index fields plain, secrets sealed.
        XCTAssertEqual(entry.title, "Bank")
        XCTAssertNotEqual(entry.passwordSealed, "hunter2-long-pass")
        XCTAssertFalse((entry.notesSealed ?? "").contains("recovery"))
        XCTAssertNotEqual(entry.totpSecretSealed, "JBSWY3DPEHPK3PXP")
        XCTAssertNotEqual(entry.customFields.first?.sealedValue, "4321")

        // On demand.
        XCTAssertEqual(vm.reveal(.password, of: entry), "hunter2-long-pass")
        XCTAssertEqual(vm.reveal(.notes, of: entry), "recovery: 1234-5678")
        XCTAssertEqual(vm.reveal(entry.customFields[0]), "4321")
        XCTAssertEqual(vm.totpCode(for: entry)?.count, 6)

        // Search covers index fields, never the sealed notes.
        vm.searchText = "recovery"
        XCTAssertTrue(vm.filteredEntries.isEmpty)
        vm.searchText = "bank"
        XCTAssertEqual(vm.filteredEntries.map(\.id), ["e1"])

        // Locked: nothing to reveal.
        vm.lock()
        XCTAssertEqual(vm.reveal(entry.passwordSealed), "")
    }

    @MainActor
    func testPasswordHealthFlagsWeakAndReusedWithoutPlaintext() async throws {
        try await seededVault { db, key in
            for (id, pw) in [("a", "same-strong-password"), ("b", "same-strong-password"), ("c", "short"), ("d", "")] {
                try db.saveEntry(PasswordEntry(id: id, title: id, passwordSealed: VaultDatabase.encryptField(pw, key: key)))
            }
        }
        let vm = PasswordManagerViewModel()
        try await vm.unlock(password: password, offerTouchID: false)
        let byID = Dictionary(vm.allEntries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertNotNil(byID["a"]?.passwordFingerprint)
        XCTAssertEqual(byID["a"]?.passwordFingerprint, byID["b"]?.passwordFingerprint, "equal passwords, equal fingerprints")
        XCTAssertNotEqual(byID["a"]?.passwordFingerprint, byID["c"]?.passwordFingerprint)
        XCTAssertEqual(byID["c"]?.passwordIsWeak, true)
        XCTAssertEqual(byID["a"]?.passwordIsWeak, false)
        XCTAssertNil(byID["d"]?.passwordFingerprint)
        // A fingerprint isn't the password's plain hash.
        let fp = try XCTUnwrap(byID["a"]?.passwordFingerprint)
        XCTAssertNil(fp.range(of: Data("same-strong-password".utf8)))
    }

    /// Notes used to be stored as plaintext: the first unlock seals them
    /// in place (backup first) once, and never twice.
    func testFirstUnlockSealsPlaintextNotesOnce() async throws {
        try await seededVault { db, _ in
            try db.saveEntry(PasswordEntry(id: "old", title: "Old"))
            // An older build's row: plaintext notes, no flag.
            try db.run("UPDATE entries SET notes = 'seed words abandon ability' WHERE id = 'old';", [])
            try db.run("DELETE FROM metadata WHERE key = 'notes_sealed';", [])
        }

        let db = VaultDatabase()
        try await db.open(password: password)
        let key = try XCTUnwrap(db.encryptionKey)
        var stored = ""
        try db.query("SELECT notes FROM entries WHERE id = 'old';", []) { stored = $0["notes"] as? String ?? "" }
        XCTAssertNotEqual(stored, "seed words abandon ability")
        XCTAssertEqual(VaultDatabase.decryptField(stored, key: key), "seed words abandon ability")
        XCTAssertEqual(db.metadataValue("notes_sealed"), "1")
        XCTAssertEqual(try db.sealPlaintextNotesIfNeeded(), 0, "runs once")
        db.close()

        let raw = try Data(contentsOf: VaultDatabase.sqliteURL)
        XCTAssertNil(raw.range(of: Data("seed words".utf8)))
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("pre-seal-notes") }
        XCTAssertFalse(backups.isEmpty, "a backup is taken before the rewrite")

        // Reopening doesn't seal the ciphertext again.
        let again = VaultDatabase()
        try await again.open(password: password)
        var after = ""
        try again.query("SELECT notes FROM entries WHERE id = 'old';", []) { after = $0["notes"] as? String ?? "" }
        XCTAssertEqual(after, stored)
        again.close()
    }

    /// Sync carries the stored ciphertext as is: no decrypt on the way out
    /// or in, apart from the empty-password marker.
    func testSecretsCrossTheWireVerbatim() throws {
        let key = Data(repeating: 5, count: 32)
        let sealedPW = try XCTUnwrap(VaultDatabase.encryptField("pw-123456789", key: key))
        let sealedNotes = try XCTUnwrap(VaultDatabase.encryptField("notes", key: key))
        let entry = PasswordEntry(title: "t", passwordSealed: sealedPW, notesSealed: sealedNotes)
        let wire = VaultEntryCodec.encryptForUpload(entry, fields: [], key: key)
        XCTAssertEqual(wire.passwordEncrypted, sealedPW)
        XCTAssertEqual(wire.notesEncrypted, sealedNotes)

        let back = try XCTUnwrap(VaultEntryCodec.decryptFromServer(wire, key: key))
        XCTAssertEqual(back.entry.passwordSealed, sealedPW)
        XCTAssertEqual(back.entry.notesSealed, sealedNotes)

        // No password: a sealed " " marker on the wire, nil again locally.
        let empty = VaultEntryCodec.encryptForUpload(PasswordEntry(title: "x"), fields: [], key: key)
        XCTAssertFalse(empty.passwordEncrypted.isEmpty)
        XCTAssertNil(try XCTUnwrap(VaultEntryCodec.decryptFromServer(empty, key: key)).entry.passwordSealed)
    }
}
