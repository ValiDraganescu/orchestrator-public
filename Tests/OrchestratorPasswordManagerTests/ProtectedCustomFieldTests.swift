import XCTest
import SQLite3
import OrchestratorCore
@testable import OrchestratorPasswordManager

/// A hidden ("protected") custom field is a further password row on an
/// entry. The flag has to survive the local vault, the schema migration
/// and the encrypted wire JSON the phone link carries.
final class ProtectedCustomFieldTests: XCTestCase {
    func testProtectedFlagRoundTripsThroughTheVault() async throws {
        let db = try await openTempVault()
        let entry = PasswordEntry(title: "Bank")
        try db.saveEntry(entry)
        let key = try XCTUnwrap(db.encryptionKey)
        try db.saveCustomField(CustomField(entryId: entry.id, key: "PIN",
                                           sealedValue: VaultDatabase.encryptField("4321", key: key) ?? "", isProtected: true))
        try db.saveCustomField(CustomField(entryId: entry.id, key: "account",
                                           sealedValue: VaultDatabase.encryptField("RO49", key: key) ?? ""))

        let fields = try db.fetchCustomFields(forEntry: entry.id)
        let byKey = Dictionary(fields.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byKey["PIN"]?.isProtected, true)
        XCTAssertEqual(VaultDatabase.decryptField(byKey["PIN"]?.sealedValue, key: key), "4321")
        XCTAssertEqual(byKey["account"]?.isProtected, false)
    }

    func testProtectedFlagRoundTripsOverTheWire() throws {
        let key = Data(repeating: 9, count: 32)
        let entry = PasswordEntry(title: "Bank")
        let fields = [
            CustomField(entryId: entry.id, key: "PIN", sealedValue: VaultDatabase.encryptField("4321", key: key) ?? "", isProtected: true),
            CustomField(entryId: entry.id, key: "account", sealedValue: VaultDatabase.encryptField("RO49", key: key) ?? ""),
        ]
        let wire = VaultEntryCodec.encryptForUpload(entry, fields: fields, key: key)
        let decoded = try XCTUnwrap(VaultEntryCodec.decryptFromServer(wire, key: key))
        let byKey = Dictionary(decoded.fields.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byKey["PIN"]?.isProtected, true)
        XCTAssertEqual(VaultDatabase.decryptField(byKey["PIN"]?.sealedValue, key: key), "4321")
        XCTAssertEqual(byKey["account"]?.isProtected, false)
    }

    /// A field JSON written before the flag existed (no "protected" key)
    /// decodes as a plain field.
    func testLegacyWireFieldDecodesAsPlain() throws {
        let key = Data(repeating: 9, count: 32)
        let entry = PasswordEntry(title: "Old")
        var wire = VaultEntryCodec.encryptForUpload(entry, fields: [], key: key)
        let json = #"[{"id":"f1","key":"accountId","value":"1234","created_at":"2026-01-01T00:00:00Z","modified_at":"2026-01-01T00:00:00Z"}]"#
        wire.customFieldsJSONEncrypted = VaultDatabase.encryptField(json, key: key)
        let decoded = try XCTUnwrap(VaultEntryCodec.decryptFromServer(wire, key: key))
        XCTAssertEqual(decoded.fields.map { VaultDatabase.decryptField($0.sealedValue, key: key) }, ["1234"])
        XCTAssertEqual(decoded.fields.map(\.isProtected), [false])
    }

    /// A v3 vault's custom_fields table gains `is_protected`, and its
    /// existing rows read as plain.
    func testV3ToCurrentMigrationAddsColumnsAndKeepsRows() throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(":memory:", &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let v3 = """
            CREATE TABLE entries (id TEXT PRIMARY KEY, rev INTEGER NOT NULL DEFAULT 0, pending_push INTEGER NOT NULL DEFAULT 0,
                favorite INTEGER, last_used_at TEXT, tags_json TEXT, shared_with_orchestrator INTEGER);
            CREATE TABLE custom_fields (id TEXT PRIMARY KEY, entry_id TEXT NOT NULL, field_key TEXT NOT NULL,
                field_value TEXT DEFAULT '', created_at TEXT NOT NULL, modified_at TEXT NOT NULL, deleted_at TEXT);
            CREATE TABLE password_attachments (id TEXT PRIMARY KEY, entry_id TEXT NOT NULL, filename TEXT NOT NULL,
                mime_type TEXT NOT NULL DEFAULT 'application/octet-stream', size INTEGER NOT NULL DEFAULT 0,
                encrypted_data TEXT, created_at TEXT NOT NULL, modified_at TEXT NOT NULL, deleted_at TEXT);
            INSERT INTO password_attachments VALUES ('a1', 'e1', 'enc', 'application/pdf', 3, x'01', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', NULL);
            CREATE TABLE metadata (key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO metadata VALUES ('schema_version', '3');
            INSERT INTO custom_fields VALUES ('f1', 'e1', 'accountId', 'x', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', NULL);
            """
        XCTAssertEqual(sqlite3_exec(db, v3, nil, nil, nil), SQLITE_OK)

        try VaultSchema.migrate(db: db!, from: 3)
        XCTAssertEqual(VaultSchema.getVersion(db: db!), VaultSchema.currentVersion)

        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT field_key, is_protected FROM custom_fields;", -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(String(cString: sqlite3_column_text(stmt, 0)), "accountId")
        XCTAssertEqual(sqlite3_column_int(stmt, 1), 0)

        // v5: attachments already in the vault are queued for upload.
        var att: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT rev, pending_push FROM password_attachments;", -1, &att, nil), SQLITE_OK)
        defer { sqlite3_finalize(att) }
        XCTAssertEqual(sqlite3_step(att), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(att, 0), 0)
        XCTAssertEqual(sqlite3_column_int(att, 1), 1)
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
