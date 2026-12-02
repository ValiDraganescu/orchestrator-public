import XCTest
import SQLite3
import OrchestratorCore
@testable import OrchestratorPasswordManager

/// Attachments: any number of files per entry, sealed in vault.sqlite,
/// opened only for a download.
final class AttachmentTests: XCTestCase {
    func testSealOpenRoundTripsAndTamperingFails() throws {
        let key = Data(repeating: 3, count: 32)
        let file = Data((0..<100_000).map { UInt8($0 % 251) })
        var sealed = try VaultDatabase.sealAttachment(file, vaultKey: key)
        XCTAssertNotEqual(sealed.dropFirst(13).prefix(64), file.prefix(64))
        XCTAssertEqual(try VaultDatabase.openAttachment(sealed, vaultKey: key), file)

        XCTAssertThrowsError(try VaultDatabase.openAttachment(sealed, vaultKey: Data(repeating: 4, count: 32)))
        sealed[sealed.count / 2] ^= 0xFF
        XCTAssertThrowsError(try VaultDatabase.openAttachment(sealed, vaultKey: key))
    }

    func testManyAttachmentsPerEntryStoreFetchDownloadDelete() async throws {
        let db = try await openTempVault()
        let key = try XCTUnwrap(db.encryptionKey)
        let entry = PasswordEntry(title: "Bank")
        try db.saveEntry(entry)

        var ids: [String] = []
        for i in 0..<12 {
            let bytes = Data("file number \(i)".utf8)
            let a = PasswordAttachment(entryId: entry.id, filename: "scan-\(i).pdf", mimeType: "application/pdf",
                                       size: bytes.count, createdAt: Date(timeIntervalSince1970: Double(1_000 + i)))
            try db.insertAttachment(a, sealed: try VaultDatabase.sealAttachment(bytes, vaultKey: key))
            ids.append(a.id)
        }

        let listed = try XCTUnwrap(try db.fetchAttachmentsByEntry()[entry.id])
        XCTAssertEqual(listed.map(\.filename), (0..<12).map { "scan-\($0).pdf" })
        XCTAssertEqual(listed[3].mimeType, "application/pdf")

        let opened = try VaultDatabase.openAttachment(try db.sealedAttachmentData(id: ids[5]), vaultKey: key)
        XCTAssertEqual(String(decoding: opened, as: UTF8.self), "file number 5")

        // An edit re-saves the entry in place: its files stay.
        entry.title = "Bank (main)"
        try db.saveEntry(entry)
        try db.saveEntry(entry, origin: .serverMerge)
        XCTAssertEqual(try db.fetchAttachmentsByEntry()[entry.id]?.count, 12)

        try db.deleteAttachment(id: ids[0])
        XCTAssertEqual(try db.fetchAttachmentsByEntry()[entry.id]?.count, 11)
        XCTAssertThrowsError(try db.sealedAttachmentData(id: ids[0]))
    }

    /// Neither the file name nor the bytes are readable in vault.sqlite.
    func testNameAndBytesAreEncryptedAtRest() async throws {
        let db = try await openTempVault()
        let key = try XCTUnwrap(db.encryptionKey)
        let entry = PasswordEntry(title: "Wallet")
        try db.saveEntry(entry)
        let secret = Data("SEED WORDS abandon ability able".utf8)
        try db.insertAttachment(PasswordAttachment(entryId: entry.id, filename: "seed-phrase.txt", size: secret.count),
                                sealed: try VaultDatabase.sealAttachment(secret, vaultKey: key))
        db.close()

        let raw = try Data(contentsOf: VaultDatabase.sqliteURL)
        XCTAssertNil(raw.range(of: Data("seed-phrase".utf8)))
        XCTAssertNil(raw.range(of: Data("SEED WORDS".utf8)))
    }

    // MARK: - Helpers

    private func openTempVault() async throws -> VaultDatabase {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vault-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        VaultDatabase.testVaultDirectoryOverride = tempDir
        let db = VaultDatabase()
        try await db.create(password: "test-password-1234567890")
        return db
    }

    override func tearDown() {
        if let dir = VaultDatabase.testVaultDirectoryOverride {
            try? FileManager.default.removeItem(at: dir)
        }
        VaultDatabase.testVaultDirectoryOverride = nil
        super.tearDown()
    }
}
