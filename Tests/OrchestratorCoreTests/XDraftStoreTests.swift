import Foundation
import XCTest
@testable import OrchestratorCore

/// X drafts: validation, the media library, persistence and the
/// draft → posting → posted lifecycle, on a throwaway database + library.
final class XDraftStoreTests: XCTestCase {
    private var dir: URL!
    private var store: XDraftStore!

    override func setUpWithError() throws {
        TestNamespaceIsolation.activate()
        dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("orc-xdrafts-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = try makeStore()
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeStore() throws -> XDraftStore {
        XDraftStore(database: try XDraftDatabase(at: dir.appendingPathComponent("xdrafts.sqlite")),
                    library: XDraftLibrary(root: dir.appendingPathComponent("library")))
    }

    @discardableResult
    private func file(_ name: String, bytes: Int = 64) throws -> URL {
        let url = dir.appendingPathComponent("src").appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8($0 % 251) }).write(to: url)
        return url
    }

    private func create(_ posts: [XDraftPostInput], kind: XDraftKind? = nil, maxChars: Int? = 280) throws -> XDraft {
        try store.create(kind: kind, title: nil, posts: posts, maxChars: maxChars,
                         creator: XDraftCreator(address: "writer:1234abcd", agentTitle: "writer"), projectRoot: dir.path)
    }

    private func problems(_ body: () throws -> Void) -> [String] {
        do { try body() } catch XDraftError.invalid(let p) { return p } catch { XCTFail("unexpected \(error)") }
        return []
    }

    // MARK: - Create + persistence

    func testCreateThreadCopiesMediaAndPersists() throws {
        let png = try file("tree.png")
        try file("demo.mp4", bytes: 2048)
        let draft = try create([
            XDraftPostInput(text: "First", media: [XDraftMediaInput(path: png.path)]),
            XDraftPostInput(text: "Second", media: [XDraftMediaInput(path: "src/demo.mp4")]), // project-relative
            XDraftPostInput(text: "Third"),
        ])
        XCTAssertTrue(draft.id.hasPrefix("xd_"))
        XCTAssertEqual(draft.kind, .thread)
        XCTAssertEqual(draft.status, .draft)
        XCTAssertEqual(draft.title, "First")
        XCTAssertEqual(draft.createdBy.address, "writer:1234abcd")
        XCTAssertEqual(draft.allMedia.map(\.type), [.image, .video])

        // Copied, so the source can go away.
        try FileManager.default.removeItem(at: dir.appendingPathComponent("src"))
        for m in draft.allMedia {
            XCTAssertTrue(FileManager.default.fileExists(atPath: store.library.url(draftID: draft.id, media: m).path))
        }

        // Survives reopening the database.
        store = try makeStore()
        XCTAssertEqual(try store.get(draft.id), draft)
        XCTAssertEqual(store.list().map(\.id), [draft.id])
    }

    func testKindDefaultsFromPostCount() throws {
        XCTAssertEqual(try create([XDraftPostInput(text: "one")]).kind, .post)
        XCTAssertEqual(try create([XDraftPostInput(text: "a"), XDraftPostInput(text: "b")]).kind, .thread)
    }

    // MARK: - Validation

    func testValidationReportsEveryProblemAtOnce() throws {
        try file("notes.txt")
        try file("big.png", bytes: 5 * 1024 * 1024 + 1)
        let p = problems {
            _ = try create([
                XDraftPostInput(text: String(repeating: "a", count: 281)),
                XDraftPostInput(text: "x", media: [XDraftMediaInput(path: "src/notes.txt")]),
                XDraftPostInput(text: "y", media: [XDraftMediaInput(path: "src/missing.png")]),
                XDraftPostInput(text: "z", media: [XDraftMediaInput(path: "src/big.png")]),
                XDraftPostInput(text: "  "),
            ])
        }
        XCTAssertEqual(p.count, 5, p.joined(separator: "\n"))
        XCTAssertTrue(p[0].contains("281 characters"))
        XCTAssertTrue(p[1].contains(".txt"))
        XCTAssertTrue(p[2].contains("file not found"))
        XCTAssertTrue(p[3].contains("5 MB"))
        XCTAssertTrue(p[4].contains("needs text or media"))
        XCTAssertTrue(store.list().isEmpty)
    }

    func testMediaMixRules() throws {
        let imgs = try (1...5).map { try file("i\($0).jpg") }
        let video = try file("v.mov")
        let gif = try file("g.gif")
        XCTAssertFalse(problems { _ = try create([XDraftPostInput(text: "t", media: imgs.prefix(5).map { XDraftMediaInput(path: $0.path) })]) }.isEmpty)
        XCTAssertNoThrow(try create([XDraftPostInput(text: "t", media: imgs.prefix(4).map { XDraftMediaInput(path: $0.path) })]))
        XCTAssertFalse(problems { _ = try create([XDraftPostInput(text: "t", media: [XDraftMediaInput(path: video.path), XDraftMediaInput(path: imgs[0].path)])]) }.isEmpty)
        XCTAssertFalse(problems { _ = try create([XDraftPostInput(text: "t", media: [XDraftMediaInput(path: gif.path), XDraftMediaInput(path: imgs[0].path)])]) }.isEmpty)
        XCTAssertNoThrow(try create([XDraftPostInput(text: "", media: [XDraftMediaInput(path: video.path)])]))
    }

    func testMaxCharsIsAParameterForPremium() throws {
        let long = String(repeating: "word ", count: 100) // 500
        XCTAssertFalse(problems { _ = try create([XDraftPostInput(text: long)]) }.isEmpty)
        XCTAssertEqual(try create([XDraftPostInput(text: long)], maxChars: 4000).maxChars, 4000)
    }

    func testPostKindTakesOnePost() {
        XCTAssertFalse(problems { _ = try create([XDraftPostInput(text: "a"), XDraftPostInput(text: "b")], kind: .post) }.isEmpty)
    }

    func testWeightedLength() {
        XCTAssertEqual(XDraftValidator.weightedLength("hello"), 5)
        XCTAssertEqual(XDraftValidator.weightedLength("see https://example.com/a/very/long/path?q=1 now"), 4 + 23 + 4)
        XCTAssertEqual(XDraftValidator.weightedLength("日本"), 4)
        XCTAssertEqual(XDraftValidator.weightedLength("ok 👍🏽"), 5)
        XCTAssertEqual(XDraftValidator.weightedLength("café — “quotes”"), 15)
    }

    // MARK: - Update

    func testUpdateKeepsMediaByIDAndPrunesDropped() throws {
        let a = try file("a.png"), b = try file("b.png")
        let draft = try create([XDraftPostInput(text: "one", media: [XDraftMediaInput(path: a.path), XDraftMediaInput(path: b.path)])])
        let keep = draft.posts[0].media[1]
        let dropped = draft.posts[0].media[0]
        let updated = try store.update(draft.id, .init(title: "Renamed", kind: .thread, posts: [
            XDraftPostInput(text: "two", media: [XDraftMediaInput(existingID: keep.id)]),
            XDraftPostInput(text: "three"),
        ]), projectRoot: dir.path)
        XCTAssertEqual(updated.title, "Renamed")
        XCTAssertEqual(updated.kind, .thread)
        XCTAssertEqual(updated.posts.map(\.text), ["two", "three"])
        XCTAssertEqual(updated.posts[0].media, [keep])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.library.url(draftID: draft.id, media: dropped).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.library.url(draftID: draft.id, media: keep).path))
    }

    func testUpdateRejectsUnknownMediaID() throws {
        let draft = try create([XDraftPostInput(text: "one")])
        XCTAssertFalse(problems { _ = try store.update(draft.id, .init(posts: [XDraftPostInput(text: "x", media: [XDraftMediaInput(existingID: "m_nope")])]), projectRoot: nil) }.isEmpty)
    }

    // MARK: - Lifecycle

    func testStatusLifecycleAndTweetLookup() throws {
        let draft = try create([XDraftPostInput(text: "a"), XDraftPostInput(text: "b"), XDraftPostInput(text: "c")])
        XCTAssertEqual(draft.nextIndex, 0)

        var d = try store.markPosted(draft.id, index: 0, tweetID: "111", url: "https://x.com/me/status/111")
        XCTAssertEqual(d.status, .posting)
        XCTAssertEqual(d.nextIndex, 1)
        XCTAssertEqual(d.lastPosted?.tweetID, "111")

        // Idempotent.
        d = try store.markPosted(draft.id, index: 0, tweetID: "111", url: nil)
        XCTAssertEqual(d.posted.count, 1)

        // Posts can't change mid-posting.
        XCTAssertFalse(problems { _ = try store.update(draft.id, .init(posts: [XDraftPostInput(text: "z")]), projectRoot: nil) }.isEmpty)
        // The title can.
        XCTAssertEqual(try store.update(draft.id, .init(title: "T"), projectRoot: nil).title, "T")

        d = try store.markPosted(draft.id, index: 1, tweetID: "222", url: nil)
        XCTAssertEqual(d.posted.last?.url, "https://x.com/i/web/status/222")
        let hit = try XCTUnwrap(store.find(tweetID: "222"))
        XCTAssertEqual(hit.draft.id, draft.id)
        XCTAssertEqual(hit.index, 1)

        d = try store.markPosted(draft.id, index: 2, tweetID: "333", url: nil)
        XCTAssertEqual(d.status, .posted)
        XCTAssertNil(d.nextIndex)
        XCTAssertEqual(store.list(status: .posted).map(\.id), [draft.id])

        XCTAssertFalse(problems { _ = try store.markPosted(draft.id, index: 3, tweetID: "444", url: nil) }.isEmpty)
        XCTAssertFalse(problems { _ = try store.markPosted(draft.id, index: 0, tweetID: "abc", url: nil) }.isEmpty)

        // reset_progress starts over and frees the posts.
        d = try store.update(draft.id, .init(posts: [XDraftPostInput(text: "fresh")], resetProgress: true), projectRoot: nil)
        XCTAssertEqual(d.status, .draft)
        XCTAssertNil(store.find(tweetID: "111"))
    }

    func testProgressStatusRule() {
        XCTAssertEqual(XDraftProgress.status(postedCount: 0, total: 3), .draft)
        XCTAssertEqual(XDraftProgress.status(postedCount: 2, total: 3), .posting)
        XCTAssertEqual(XDraftProgress.status(postedCount: 3, total: 3), .posted)
    }

    // MARK: - Media chunks + delete

    func testReadChunksReassembleTheFile() throws {
        let src = try file("clip.mp4", bytes: 1_300_000)
        let draft = try create([XDraftPostInput(text: "", media: [XDraftMediaInput(path: src.path)])])
        let mid = draft.posts[0].media[0].id
        var assembled = Data()
        var offset: Int64 = 0
        var chunks = 0
        while true {
            let (_, chunk) = try store.readChunk(draftID: draft.id, mediaID: mid, offset: offset)
            XCTAssertLessThanOrEqual(chunk.data.count, XDraftLibrary.maxChunkBytes)
            assembled.append(chunk.data)
            offset += Int64(chunk.data.count)
            chunks += 1
            if chunk.done { break }
        }
        XCTAssertEqual(chunks, 3)
        XCTAssertEqual(assembled, try Data(contentsOf: src))
        XCTAssertThrowsError(try store.readChunk(draftID: draft.id, mediaID: mid, offset: 2_000_000))
    }

    func testDeleteRemovesRowAndMedia() throws {
        let src = try file("a.webp")
        let draft = try create([XDraftPostInput(text: "a", media: [XDraftMediaInput(path: src.path)])])
        try store.delete(draft.id)
        XCTAssertThrowsError(try store.get(draft.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.library.folder(for: draft.id).path))
    }

    func testRefusesDatabaseFromTheFuture() throws {
        let url = dir.appendingPathComponent("future.sqlite")
        _ = try XDraftDatabase(at: url)
        var db: OpaquePointer?
        sqlite3_open(url.path, &db)
        sqlite3_exec(db, "UPDATE schema_meta SET version = 99;", nil, nil, nil)
        sqlite3_close(db)
        XCTAssertThrowsError(try XDraftDatabase(at: url))
    }
}

import SQLite3
