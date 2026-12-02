import SQLite3
import XCTest
import OrchestratorCore
@testable import OrchestratorPasswordManager

/// Age key pairs and saved recipients as vault items: sealed at rest, kept
/// out of the logins, synced through the hub, and the file flows (encrypt,
/// view in memory, save decrypted).
final class AgeVaultTests: XCTestCase {
    private let password = "age-vault-pw"
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("age-vault-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        VaultDatabase.testVaultDirectoryOverride = dir
    }

    override func tearDown() async throws {
        VaultDatabase.testVaultDirectoryOverride = nil
        try? FileManager.default.removeItem(at: dir)
    }

    @MainActor
    private func unlockedVM(sync: VaultSyncChannel? = nil) async throws -> PasswordManagerViewModel {
        let db = VaultDatabase()
        try await db.create(password: password)
        db.close()
        let vm = PasswordManagerViewModel()
        if let sync { vm.attachSync(sync) }
        try await vm.unlock(password: password, offerTouchID: false)
        return vm
    }

    @MainActor
    func testKeysAreSealedSeparateFromLoginsAndSurviveRelock() async throws {
        let vm = try await unlockedVM()
        _ = vm.createEntry()
        let key = try XCTUnwrap(vm.createAgeKey(name: "Personal"))
        _ = try vm.addAgeRecipient(name: "Ana", publicKey: AgeKeys.generate().recipient)

        XCTAssertEqual(vm.allEntries.count, 1, "age items stay out of the Passwords list")
        XCTAssertEqual(vm.ageIdentities.map(\.title), ["Personal"])
        XCTAssertEqual(vm.ageRecipients.map(\.title), ["Ana"])
        let secret = vm.reveal(.password, of: key)
        XCTAssertTrue(secret.hasPrefix("AGE-SECRET-KEY-1"))
        XCTAssertEqual(AgeKeys.recipient(ofIdentity: secret), key.username)
        XCTAssertFalse(key.passwordSealed?.contains("AGE-SECRET") ?? true, "sealed in memory")

        // Not on disk in the clear either.
        let raw = try Data(contentsOf: dir.appendingPathComponent("vault.sqlite"))
        XCTAssertNil(raw.range(of: Data(secret.utf8)))

        vm.lock()
        XCTAssertTrue(vm.ageIdentities.isEmpty)
        try await vm.unlock(password: password, offerTouchID: false)
        XCTAssertEqual(vm.ageIdentities.first?.username, key.username)
        XCTAssertEqual(vm.reveal(.password, of: try XCTUnwrap(vm.ageIdentities.first)), secret)
    }

    @MainActor
    func testRecipientsAreValidatedAndDeduplicated() async throws {
        let vm = try await unlockedVM()
        XCTAssertThrowsError(try vm.addAgeRecipient(name: "x", publicKey: "age1nope"))
        let pub = AgeKeys.generate().recipient
        _ = try vm.addAgeRecipient(name: "Ana", publicKey: " \(pub)\n")
        XCTAssertThrowsError(try vm.addAgeRecipient(name: "Ana again", publicKey: pub))
    }

    @MainActor
    func testImportSkipsKeysAlreadyInTheVault() async throws {
        let vm = try await unlockedVM()
        let pair = AgeKeys.generate()
        let file = AgeKeys.keyFile(identity: pair.identity, recipient: pair.recipient)
        XCTAssertEqual(vm.importAgeKeyFile(file, name: "laptop"), 1)
        XCTAssertEqual(vm.importAgeKeyFile(file, name: "laptop"), 0)
        XCTAssertEqual(vm.ageIdentities.map(\.username), [pair.recipient])
        XCTAssertEqual(vm.ageKeyFile(try XCTUnwrap(vm.ageIdentities.first)).map(AgeKeys.parseKeyFile)?.first?.identity, pair.identity)
    }

    /// The kind crosses the wire, so the phone files keys under keys.
    func testKindRoundTripsOverTheWire() throws {
        let key = Data(repeating: 7, count: 32)
        let entry = PasswordEntry(kind: .ageIdentity, title: "Personal", username: "age1x",
                                  passwordSealed: VaultDatabase.encryptField("AGE-SECRET-KEY-1X", key: key))
        let wire = VaultEntryCodec.encryptForUpload(entry, fields: [], key: key)
        XCTAssertEqual(wire.kind, "age_identity")
        XCTAssertEqual(VaultEntryCodec.decryptFromServer(wire, key: key)?.entry.kind, .ageIdentity)
        let login = VaultEntryCodec.encryptForUpload(PasswordEntry(title: "x"), fields: [], key: key)
        XCTAssertNil(login.kind, "a login's wire JSON is unchanged")
        XCTAssertEqual(VaultEntryCodec.decryptFromServer(login, key: key)?.entry.kind, .login)
    }

    /// A key made on the Mac reaches the hub (secret still sealed, kind
    /// set), and one the phone adds lands under the Mac's keys.
    @MainActor
    func testKeysSyncThroughTheHub() async throws {
        let store = try VaultHubStore(at: dir.appendingPathComponent("phone-link.sqlite"))
        let vm = try await unlockedVM(sync: SeedLinkTests.StoreChannel(store))
        await vm.pullFromLink() // seeds the hub
        let vaultKey = try XCTUnwrap(vm.database.encryptionKey)

        let made = try XCTUnwrap(vm.createAgeKey(name: "Mac key"))
        var onHub: EncryptedVaultEntry?
        for _ in 0..<50 {
            onHub = try await store.list(sinceRev: nil).entries.first { $0.id == made.id }
            if onHub != nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let wire = try XCTUnwrap(onHub)
        XCTAssertEqual(wire.kind, "age_identity")
        XCTAssertEqual(wire.passwordEncrypted, made.passwordSealed, "the secret crosses sealed, verbatim")

        let phonePair = AgeKeys.generate()
        let phoneEntry = PasswordEntry(kind: .ageIdentity, title: "Phone key", username: phonePair.recipient,
                                       passwordSealed: VaultDatabase.encryptField(phonePair.identity, key: vaultKey))
        _ = try await store.upsert(VaultEntryCodec.encryptForUpload(phoneEntry, fields: [], key: vaultKey))
        await vm.pullFromLink()
        XCTAssertEqual(Set(vm.ageIdentities.map(\.title)), ["Mac key", "Phone key"])
        XCTAssertTrue(vm.allEntries.isEmpty)
        let synced = try XCTUnwrap(vm.ageIdentities.first { $0.title == "Phone key" })
        XCTAssertEqual(vm.reveal(.password, of: synced), phonePair.identity)

        // A delete on the phone removes it here.
        _ = try await store.delete(id: phoneEntry.id)
        await vm.pullFromLink()
        XCTAssertEqual(vm.ageIdentities.map(\.title), ["Mac key"])
    }

    @MainActor
    func testEncryptViewInMemoryAndSaveDecrypted() async throws {
        let vm = try await unlockedVM()
        let mine = try XCTUnwrap(vm.createAgeKey(name: "Mine"))
        let other = try XCTUnwrap(vm.createAgeKey(name: "Other"))
        let plain = dir.appendingPathComponent("tax-return.txt")
        let bytes = Data(String(repeating: "line of a big text file\n", count: 10_000).utf8)
        try bytes.write(to: plain)
        let sealed = dir.appendingPathComponent("tax-return.txt.age")
        try await vm.ageEncrypt(plain, to: sealed, recipients: [mine.username], passphrase: nil, armor: true)
        XCTAssertTrue(try String(contentsOf: sealed, encoding: .utf8).hasPrefix("-----BEGIN AGE ENCRYPTED FILE-----"))
        let info = try await vm.ageInspect(sealed)
        XCTAssertEqual(info, Age.HeaderInfo(isPassphrase: false, x25519Count: 1, isArmored: true))

        // View: in memory only, nothing new on disk.
        let before = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        try await vm.ageOpen(sealed, keys: [], passphrase: nil) // tries every key
        let open = try XCTUnwrap(vm.ageOpenFile)
        XCTAssertEqual(open.data, bytes)
        XCTAssertEqual(open.filename, "tax-return.txt")
        XCTAssertEqual(open.openedWith, "Mine")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), before)
        vm.closeAgeFile()
        XCTAssertNil(vm.ageOpenFile)

        // The wrong key is refused, and leaves no partial file.
        let out = dir.appendingPathComponent("out.txt")
        do {
            try await vm.ageDecrypt(sealed, to: out, keys: [other], passphrase: nil)
            XCTFail("the other key opened it")
        } catch {
            XCTAssertEqual(error as? Age.AgeError, .noMatchingKey)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), before)

        // Save decrypted, with the right key.
        let opener = try await vm.ageDecrypt(sealed, to: out, keys: [mine], passphrase: nil)
        XCTAssertEqual(opener, "Mine")
        XCTAssertEqual(try Data(contentsOf: out), bytes)

        // Locking drops an open file.
        try await vm.ageOpen(sealed, keys: [mine], passphrase: nil)
        XCTAssertNotNil(vm.ageOpenFile)
        vm.lock()
        XCTAssertNil(vm.ageOpenFile)
    }

    @MainActor
    func testPassphraseFiles() async throws {
        let vm = try await unlockedVM()
        let plain = dir.appendingPathComponent("note.md")
        try Data("# hi".utf8).write(to: plain)
        let sealed = dir.appendingPathComponent("note.md.age")
        // age's work factor 18 takes ~25 s per scrypt in a debug build.
        PasswordManagerViewModel.agePassphraseLogN = 10
        defer { PasswordManagerViewModel.agePassphraseLogN = 18 }
        try await vm.ageEncrypt(plain, to: sealed, recipients: [], passphrase: "pw", armor: false)
        let info = try await vm.ageInspect(sealed)
        XCTAssertTrue(info.isPassphrase)
        try await vm.ageOpen(sealed, keys: [], passphrase: "pw")
        XCTAssertEqual(vm.ageOpenFile?.data, Data("# hi".utf8))
        XCTAssertEqual(vm.ageOpenFile?.openedWith, "passphrase")
    }

    func testDecryptedNames() {
        XCTAssertEqual(PasswordManagerViewModel.decryptedName(URL(fileURLWithPath: "/x/a.pdf.age")), "a.pdf")
        XCTAssertEqual(PasswordManagerViewModel.decryptedName(URL(fileURLWithPath: "/x/blob")), "blob.decrypted")
    }

    /// v5 vaults gain `entries.kind`; existing rows are logins.
    func testV5ToV6AddsKind() throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(":memory:", &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let v5 = """
            CREATE TABLE entries (id TEXT PRIMARY KEY, title TEXT);
            INSERT INTO entries VALUES ('e1', 'bank');
            CREATE TABLE metadata (key TEXT PRIMARY KEY, value TEXT);
            """
        XCTAssertEqual(sqlite3_exec(db, v5, nil, nil, nil), SQLITE_OK)
        try VaultSchema.migrate(db: db!, from: 5)
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT kind FROM entries;", -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(String(cString: sqlite3_column_text(stmt, 0)), "login")
    }
}
