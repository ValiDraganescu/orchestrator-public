import XCTest
import OrchestratorCore
@testable import OrchestratorPasswordManager

/// The Mac's first run on the phone link: the hub store is empty, the
/// vault is full of rows that went through the old Go bridge. Unlocking
/// must copy every row — tombstones and never-pushed rows included — into
/// the hub, numbered above every rev the devices already hold.
final class SeedLinkTests: XCTestCase {
    private let password = "seed-link-pw"
    private var dir: URL!

    /// `VaultSyncChannel` over a real `VaultHubStore`, no network.
    final class StoreChannel: VaultSyncChannel, @unchecked Sendable {
        let store: VaultHubStore
        private let events = LinkEventStream<VaultEvent>()
        init(_ store: VaultHubStore) { self.store = store }
        var vaultEvents: AsyncStream<VaultEvent> { events.stream }
        var seedsEmptyHub: Bool { seeds }
        var seeds = true
        func vaultList(sinceRev: Int64?) async throws -> VaultListResult { try await store.list(sinceRev: sinceRev) }
        func vaultUpsert(_ entry: EncryptedVaultEntry) async throws -> VaultRevResult { try await store.upsert(entry) }
        func vaultDelete(id: String) async throws -> VaultRevResult { try await store.delete(id: id) }
        func getSalt() async throws -> VaultSaltResult { try await store.salt() }
        func setSalt(_ salt: String, baseRev: Int64?) async throws -> VaultRevResult { try await store.setSalt(salt, baseRev: baseRev) }
        func attachmentList(sinceRev: Int64?) async throws -> VaultAttachmentListResult { try await store.attachmentList(sinceRev: sinceRev) }
        func attachmentPut(_ chunk: VaultAttachmentPutRequest) async throws -> VaultAttachmentPutResult { try await store.attachmentPut(chunk) }
        func attachmentGet(id: String, index: Int) async throws -> VaultAttachmentChunk { try await store.attachmentGet(id: id, index: index) }
        func attachmentDelete(id: String) async throws -> VaultRevResult { try await store.attachmentDelete(id: id) }
    }

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("seed-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        VaultDatabase.testVaultDirectoryOverride = dir
    }

    override func tearDown() async throws {
        VaultDatabase.testVaultDirectoryOverride = nil
        try? FileManager.default.removeItem(at: dir)
    }

    func testUnlockSeedsAnEmptyHubFromTheVault() async throws {
        // A vault that synced through the old bridge up to rev 1148.
        let db = VaultDatabase()
        try await db.create(password: password)
        let synced = PasswordEntry(id: "synced", title: "github.com", username: "me", passwordSealed: VaultDatabase.encryptField("s3cret", key: try XCTUnwrap(db.encryptionKey)))
        synced.rev = 1148
        try db.saveEntry(synced, origin: .serverMerge)
        let neverPushed = PasswordEntry(id: "never-pushed", title: "copernicus", passwordSealed: VaultDatabase.encryptField("pw", key: try XCTUnwrap(db.encryptionKey)))
        try db.saveEntry(neverPushed, origin: .serverMerge)
        let deleted = PasswordEntry(id: "deleted", title: "shopfront", passwordSealed: VaultDatabase.encryptField("x", key: try XCTUnwrap(db.encryptionKey)))
        try db.saveEntry(deleted)
        try db.deleteEntry(deleted)
        try db.updateHeaderLastSeenRev(1148)
        let salt = try XCTUnwrap(db.header?.kdf.salt)
        db.close()

        let store = try VaultHubStore(at: dir.appendingPathComponent("phone-link.sqlite"))
        let vm = await PasswordManagerViewModel()
        await vm.attachSync(StoreChannel(store))
        try await vm.unlock(password: password, offerTouchID: false)
        await vm.pullFromLink()
        // Unlock starts a pull of its own. When that one is the seeder, the
        // pull above returns at once ("seed once"): wait for the seed to end
        // instead of reading the hub and the vault halfway through it.
        let deadline = Date().addingTimeInterval(20)
        while await vm.isSeeding, Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }

        let hubSalt = try await store.salt()
        XCTAssertEqual(hubSalt.salt, salt.base64EncodedString())
        let hub = try await store.list(sinceRev: 1148)
        XCTAssertEqual(Set(hub.entries.map(\.id)), ["synced", "never-pushed", "deleted"],
                       "a device that last saw rev 1148 must get every seeded row")
        XCTAssertNotNil(hub.entries.first { $0.id == "deleted" }?.deletedAt, "a deletion travels as a tombstone")
        XCTAssertNil(hub.entries.first { $0.id == "synced" }?.deletedAt)

        // The hub never sees plaintext.
        for entry in hub.entries {
            XCTAssertFalse(entry.titleEncrypted.contains("github"))
            XCTAssertFalse(entry.passwordEncrypted.contains("s3cret"))
        }

        // Local rows now carry the hub's revs and nothing is left pending.
        let reopened = VaultDatabase()
        try await reopened.open(password: password)
        defer { reopened.close() }
        XCTAssertTrue(try reopened.fetchPendingPushEntries().isEmpty)
        let local = try reopened.fetchAllEntriesIncludingDeleted()
        XCTAssertTrue(local.allSatisfy { $0.rev > 1148 }, "\(local.map(\.rev))")
        XCTAssertEqual(reopened.header?.lastSeenRev, hub.rev)

        // A second pull doesn't seed again.
        await vm.pullFromLink()
        let after = try await store.currentRev()
        XCTAssertEqual(after, hub.rev)
    }

    func testAPhoneFindingAnEmptyHubWaitsForTheMac() async throws {
        let db = VaultDatabase()
        try await db.create(password: password)
        try db.saveEntry(PasswordEntry(id: "phone-only", title: "x", passwordSealed: VaultDatabase.encryptField("y", key: try XCTUnwrap(db.encryptionKey))), origin: .serverMerge)
        db.close()

        let store = try VaultHubStore(at: dir.appendingPathComponent("phone-link.sqlite"))
        let channel = StoreChannel(store)
        channel.seeds = false
        let vm = await PasswordManagerViewModel()
        await vm.attachSync(channel)
        try await vm.unlock(password: password, offerTouchID: false)
        await vm.pullFromLink()

        let salt = try await store.salt()
        XCTAssertEqual(salt.salt, "")
        let rev = try await store.currentRev()
        XCTAssertEqual(rev, 0)
    }
}
