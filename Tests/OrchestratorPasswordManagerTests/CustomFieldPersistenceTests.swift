import XCTest
import OrchestratorCore
@testable import OrchestratorPasswordManager

/// Custom fields hang off `entries` with `ON DELETE CASCADE`, and the
/// vault runs with `PRAGMA foreign_keys = ON`. Any write to the parent
/// row must therefore update in place — a delete-then-insert (`INSERT OR
/// REPLACE`) fires the cascade and silently drops every field.
final class CustomFieldPersistenceTests: XCTestCase {

    /// Re-saving the entry (an edit, `markUsed` on copy, the share
    /// toggle, a server merge) must keep its custom fields.
    func testResavingEntryKeepsCustomFields() async throws {
        let db = try await openTempVault()
        let entry = PasswordEntry(title: "AWS")
        try db.saveEntry(entry)
        try db.saveCustomField(CustomField(entryId: entry.id, key: "accountId", sealedValue: "sealed"))

        entry.title = "AWS root"
        entry.lastUsedAt = Date()
        try db.saveEntry(entry)
        try db.saveEntry(entry, origin: .serverMerge)

        let fields = try db.fetchCustomFields(forEntry: entry.id)
        XCTAssertEqual(fields.map(\.key), ["accountId"])
        XCTAssertEqual(try db.fetchEntries().first?.title, "AWS root")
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
