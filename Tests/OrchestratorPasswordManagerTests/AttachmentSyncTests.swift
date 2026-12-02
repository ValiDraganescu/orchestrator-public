import XCTest
import OrchestratorCore
@testable import OrchestratorPasswordManager

/// Attachments sync both ways through the hub: the Mac's view model on one
/// side, a "phone" writing the hub directly (with the same vault key, as
/// the real phone has) on the other.
final class AttachmentSyncTests: XCTestCase {
    private let password = "attachment-sync-pw"
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("att-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        VaultDatabase.testVaultDirectoryOverride = dir
    }

    override func tearDown() async throws {
        VaultDatabase.testVaultDirectoryOverride = nil
        try? FileManager.default.removeItem(at: dir)
    }

    @MainActor
    func testFilesSyncBothWaysIncludingDeletes() async throws {
        let db = VaultDatabase()
        try await db.create(password: password)
        db.close()

        let store = try VaultHubStore(at: dir.appendingPathComponent("phone-link.sqlite"))
        let vm = PasswordManagerViewModel()
        vm.attachSync(SeedLinkTests.StoreChannel(store))
        try await vm.unlock(password: password, offerTouchID: false)
        await vm.pullFromLink() // seeds the empty hub
        let key = try XCTUnwrap(vm.database.encryptionKey)

        // Mac attaches a file (bigger than one chunk).
        let entry = vm.createEntry()
        let macBytes = Data((0..<(VaultAttachmentMeta.chunkSize + 777)).map { UInt8($0 % 241) })
        let macFile = dir.appendingPathComponent("recovery-codes.pdf")
        try macBytes.write(to: macFile)
        let failures = await vm.addAttachments([macFile], to: entry)
        XCTAssertEqual(failures, [])
        try await settle(vm) { try await store.attachmentList(sinceRev: nil).attachments.count == 1 }

        // The hub holds it sealed: opening needs the vault key, and the name is encrypted.
        let onHub = try await store.attachmentList(sinceRev: nil).attachments[0]
        XCTAssertEqual(onHub.entryID, entry.id)
        XCTAssertEqual(VaultDatabase.decryptField(onHub.filenameEncrypted, key: key), "recovery-codes.pdf")
        var sealed = Data()
        for i in 0..<onHub.chunkCount { sealed.append(try await store.attachmentGet(id: onHub.id, index: i).data) }
        XCTAssertNil(sealed.range(of: macBytes.prefix(64)))
        XCTAssertEqual(try VaultDatabase.openAttachment(sealed, vaultKey: key), macBytes)

        // The phone attaches a file to the same entry.
        let phoneBytes = Data("passport scan".utf8)
        let phoneSealed = try VaultDatabase.sealAttachment(phoneBytes, vaultKey: key)
        let phoneMeta = VaultAttachmentMeta(
            id: "phone-file", entryID: entry.id,
            filenameEncrypted: try XCTUnwrap(VaultDatabase.encryptField("passport.jpg", key: key)),
            mimeType: "image/jpeg", size: phoneBytes.count, sealedSize: phoneSealed.count,
            chunkCount: 1, createdAt: "2026-11-07T12:00:00Z")
        _ = try await store.attachmentPut(VaultAttachmentPutRequest(meta: phoneMeta, index: 0, data: phoneSealed))
        await vm.syncAttachments()

        var live = try XCTUnwrap(vm.allEntries.first { $0.id == entry.id })
        XCTAssertEqual(Set(live.attachments.map(\.filename)), ["recovery-codes.pdf", "passport.jpg"])
        let phoneAttachment = try XCTUnwrap(live.attachments.first { $0.id == "phone-file" })
        XCTAssertEqual(phoneAttachment.mimeType, "image/jpeg")
        let downloaded = try await vm.attachmentData(phoneAttachment)
        XCTAssertEqual(downloaded, phoneBytes)

        // The phone deletes the Mac's file; the Mac deletes the phone's.
        _ = try await store.attachmentDelete(id: onHub.id)
        await vm.syncAttachments()
        live = try XCTUnwrap(vm.allEntries.first { $0.id == entry.id })
        XCTAssertEqual(live.attachments.map(\.id), ["phone-file"])

        vm.deleteAttachment(phoneAttachment)
        try await settle(vm) {
            try await store.attachmentList(sinceRev: nil).attachments.allSatisfy(\.deleted)
        }
        XCTAssertTrue(try XCTUnwrap(vm.allEntries.first { $0.id == entry.id }).attachments.isEmpty)
    }

    /// An edit saved from the viewer: new bytes under a new id (the hub
    /// keeps an id's bytes fixed), same name and place, the old one a
    /// tombstone, and the phone side gets the new contents.
    @MainActor
    func testReplacingAnAttachmentSyncsTheNewContents() async throws {
        let db = VaultDatabase()
        try await db.create(password: password)
        db.close()

        let store = try VaultHubStore(at: dir.appendingPathComponent("phone-link.sqlite"))
        let vm = PasswordManagerViewModel()
        vm.attachSync(SeedLinkTests.StoreChannel(store))
        try await vm.unlock(password: password, offerTouchID: false)
        await vm.pullFromLink()
        let key = try XCTUnwrap(vm.database.encryptionKey)

        let entry = vm.createEntry()
        let file = dir.appendingPathComponent("env.json")
        try Data(#"{"a":1}"#.utf8).write(to: file)
        let failures = await vm.addAttachments([file], to: entry)
        XCTAssertEqual(failures, [])
        try await settle(vm) { try await store.attachmentList(sinceRev: nil).attachments.count == 1 }
        let original = try XCTUnwrap(vm.allEntries.first { $0.id == entry.id }?.attachments.first)

        let edited = Data("{\n  \"a\": 2\n}\n".utf8)
        let saved = try await vm.replaceAttachment(original, with: edited)
        XCTAssertNotEqual(saved.id, original.id)

        let live = try XCTUnwrap(vm.allEntries.first { $0.id == entry.id })
        XCTAssertEqual(live.attachments.map(\.id), [saved.id])
        XCTAssertEqual(live.attachments[0].filename, "env.json")
        XCTAssertEqual(live.attachments[0].size, edited.count)
        XCTAssertEqual(live.attachments[0].createdAt.timeIntervalSince1970, original.createdAt.timeIntervalSince1970, accuracy: 1)
        let reopened = try await vm.attachmentData(live.attachments[0])
        XCTAssertEqual(reopened, edited)

        try await settle(vm) {
            let all = try await store.attachmentList(sinceRev: nil).attachments
            return all.first { $0.id == original.id }?.deleted == true
                && all.first { $0.id == saved.id }.map { !$0.deleted } == true
        }
        let onHub = try await store.attachmentList(sinceRev: nil).attachments.first { $0.id == saved.id }!
        var sealed = Data()
        for i in 0..<onHub.chunkCount { sealed.append(try await store.attachmentGet(id: onHub.id, index: i).data) }
        XCTAssertEqual(try VaultDatabase.openAttachment(sealed, vaultKey: key), edited)
    }

    /// Re-run sync until `done` holds (a background sync may hold the
    /// coalescing flag when the test asks).
    @MainActor
    private func settle(_ vm: PasswordManagerViewModel, _ done: () async throws -> Bool) async throws {
        for _ in 0..<50 {
            await vm.syncAttachments()
            if try await done() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("sync did not settle")
    }
}
