import XCTest
@testable import OrchestratorCore

/// The hub's side of attachment sync: chunked uploads, listing, download,
/// tombstones. Bytes are opaque (sealed by the device) to the hub.
final class VaultHubAttachmentTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("hub-att-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func store() throws -> VaultHubStore {
        try VaultHubStore(at: dir.appendingPathComponent("phone-link.sqlite"))
    }

    private func meta(_ id: String, sealed: Data) -> VaultAttachmentMeta {
        VaultAttachmentMeta(id: id, entryID: "e1", filenameEncrypted: "enc-name", mimeType: "application/pdf",
                            size: sealed.count - 29, sealedSize: sealed.count,
                            chunkCount: VaultAttachmentMeta.chunkCount(sealedSize: sealed.count),
                            createdAt: "2026-11-07T10:00:00Z")
    }

    private func upload(_ s: VaultHubStore, _ m: VaultAttachmentMeta, _ sealed: Data) async throws -> VaultAttachmentPutResult {
        var result = VaultAttachmentPutResult(complete: false, rev: 0)
        for i in 0..<m.chunkCount {
            let lo = i * VaultAttachmentMeta.chunkSize
            let hi = min(sealed.count, lo + VaultAttachmentMeta.chunkSize)
            result = try await s.attachmentPut(VaultAttachmentPutRequest(meta: m, index: i, data: sealed.subdata(in: lo..<hi)))
        }
        return result
    }

    func testMultiChunkUploadListsOnlyWhenCompleteAndDownloadsByteForByte() async throws {
        let s = try store()
        let sealed = Data((0..<(VaultAttachmentMeta.chunkSize * 2 + 12345)).map { UInt8($0 % 253) })
        let m = meta("a1", sealed: sealed)
        XCTAssertEqual(m.chunkCount, 3)

        let first = try await s.attachmentPut(VaultAttachmentPutRequest(meta: m, index: 0, data: sealed.prefix(VaultAttachmentMeta.chunkSize)))
        XCTAssertFalse(first.complete)
        let midway = try await s.attachmentList(sinceRev: nil)
        XCTAssertTrue(midway.attachments.isEmpty, "a half-uploaded file is invisible")

        // Restart from chunk 0 (a dropped connection), then finish.
        let done = try await upload(s, m, sealed)
        XCTAssertTrue(done.complete)
        XCTAssertGreaterThan(done.rev, 0)

        let listed = try await s.attachmentList(sinceRev: nil)
        XCTAssertEqual(listed.attachments.map(\.id), ["a1"])
        XCTAssertEqual(listed.attachments.first?.rev, done.rev)

        var back = Data()
        for i in 0..<m.chunkCount { back.append(try await s.attachmentGet(id: "a1", index: i).data) }
        XCTAssertEqual(back, sealed)

        // Uploading it again is a no-op answering the same rev.
        let again = try await s.attachmentPut(VaultAttachmentPutRequest(meta: m, index: 0, data: sealed.prefix(10)))
        XCTAssertEqual(again, VaultAttachmentPutResult(complete: true, rev: done.rev))
        let since = try await s.attachmentList(sinceRev: done.rev)
        XCTAssertTrue(since.attachments.isEmpty)
    }

    func testOutOfOrderChunkIsRefused() async throws {
        let s = try store()
        let sealed = Data(repeating: 7, count: VaultAttachmentMeta.chunkSize + 10)
        let m = meta("a2", sealed: sealed)
        do {
            _ = try await s.attachmentPut(VaultAttachmentPutRequest(meta: m, index: 1, data: Data(repeating: 7, count: 10)))
            XCTFail("chunk 1 before chunk 0 must be refused")
        } catch let error as LinkError {
            XCTAssertEqual(error.code, "restart")
        }
    }

    func testDeleteTombstonesDropsBytesAndRefusesReupload() async throws {
        let s = try store()
        let sealed = Data(repeating: 1, count: 100)
        let m = meta("a3", sealed: sealed)
        _ = try await upload(s, m, sealed)
        let del = try await s.attachmentDelete(id: "a3")

        let listed = try await s.attachmentList(sinceRev: del.rev - 1)
        XCTAssertEqual(listed.attachments.map(\.deleted), [true])
        do {
            _ = try await s.attachmentGet(id: "a3", index: 0)
            XCTFail("a deleted file has no bytes")
        } catch {}
        do {
            _ = try await upload(s, m, sealed)
            XCTFail("a delete is final")
        } catch let error as LinkError {
            XCTAssertEqual(error.code, "deleted")
        }

        // Deleting an id the hub never saw still leaves a tombstone.
        let unknown = try await s.attachmentDelete(id: "never-seen")
        XCTAssertGreaterThan(unknown.rev, del.rev)
    }

    func testEventPayloadRoundTrips() {
        for event in [VaultEvent.attachmentUpdated(id: "x", rev: 4), .attachmentDeleted(id: "y", rev: 5)] {
            XCTAssertEqual(VaultEvent.decode(event.payload), event)
        }
    }
}
