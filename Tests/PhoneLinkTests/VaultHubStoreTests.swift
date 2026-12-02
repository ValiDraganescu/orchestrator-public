import XCTest
@testable import OrchestratorCore

final class VaultHubStoreTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("hub-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func store() throws -> VaultHubStore {
        try VaultHubStore(at: dir.appendingPathComponent("phone-link.sqlite"))
    }

    static func entry(_ id: String, title: String = "t", deletedAt: String? = nil) -> EncryptedVaultEntry {
        EncryptedVaultEntry(id: id, titleEncrypted: title, passwordEncrypted: "p", rev: 0,
                            createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z",
                            deletedAt: deletedAt, favorite: true, tags: ["x"])
    }

    func testEveryChangeBumpsOneCounterAndListFiltersBySinceRev() async throws {
        let s = try store()
        let a = try await s.upsert(Self.entry("a"))
        let b = try await s.upsert(Self.entry("b"))
        let a2 = try await s.upsert(Self.entry("a", title: "t2"))
        XCTAssertEqual([a.rev, b.rev, a2.rev], [1, 2, 3])

        let all = try await s.list(sinceRev: nil)
        XCTAssertEqual(all.rev, 3)
        XCTAssertEqual(all.entries.map(\.id), ["b", "a"])
        XCTAssertEqual(all.entries.last?.titleEncrypted, "t2")
        XCTAssertEqual(all.entries.last?.rev, 3)

        let since = try await s.list(sinceRev: 2)
        XCTAssertEqual(since.entries.map(\.id), ["a"])
    }

    func testMetadataTheGoBridgeDroppedSurvives() async throws {
        let s = try store()
        _ = try await s.upsert(Self.entry("a"))
        let got = try await s.list(sinceRev: nil).entries.first
        XCTAssertEqual(got?.favorite, true)
        XCTAssertEqual(got?.tags, ["x"])
    }

    func testDeletingAnUnknownIDRecordsATombstoneInsteadOfFailing() async throws {
        let s = try store()
        let result = try await s.delete(id: "never-seen")
        XCTAssertEqual(result.rev, 1)
        let listed = try await s.list(sinceRev: 0).entries
        XCTAssertEqual(listed.map(\.id), ["never-seen"])
        XCTAssertNotNil(listed.first?.deletedAt)
    }

    func testDeleteKeepsTheEntryAsATombstoneWithANewRev() async throws {
        let s = try store()
        _ = try await s.upsert(Self.entry("a"))
        let del = try await s.delete(id: "a")
        let since = try await s.list(sinceRev: 1).entries
        XCTAssertEqual(since.map(\.id), ["a"])
        XCTAssertEqual(since.first?.rev, del.rev)
        XCTAssertNotNil(since.first?.deletedAt)
    }

    func testSetSaltWithABaseRevNumbersEveryNewRowAboveIt() async throws {
        let s = try store()
        let empty = try await s.salt()
        XCTAssertEqual(empty.salt, "")
        _ = try await s.setSalt("c2FsdA==", baseRev: 1148)
        let seeded = try await s.upsert(Self.entry("a"))
        XCTAssertGreaterThan(seeded.rev, 1148)
        // A device that last saw rev 1148 on the old bridge gets the row.
        let since = try await s.list(sinceRev: 1148).entries
        XCTAssertEqual(since.map(\.id), ["a"])
        let salt = try await s.salt()
        XCTAssertEqual(salt.salt, "c2FsdA==")
        // A lower base never moves the counter back.
        _ = try await s.setSalt("c2FsdA==", baseRev: 5)
        let next = try await s.upsert(Self.entry("b"))
        XCTAssertGreaterThan(next.rev, seeded.rev)
    }

    func testRowsSurviveReopening() async throws {
        do {
            let s = try store()
            _ = try await s.upsert(Self.entry("a"))
        }
        let reopened = try store()
        let list = try await reopened.list(sinceRev: nil)
        XCTAssertEqual(list.entries.map(\.id), ["a"])
        XCTAssertEqual(list.rev, 1)
    }

    func testAnEntryWithoutTitleOrPasswordIsRefused() async throws {
        let s = try store()
        var bad = Self.entry("a")
        bad.passwordEncrypted = ""
        do {
            _ = try await s.upsert(bad)
            XCTFail("expected a refusal")
        } catch let error as LinkError {
            XCTAssertEqual(error.code, "invalid")
        }
    }
}
