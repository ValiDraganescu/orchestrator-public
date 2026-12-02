import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import OrchestratorCore

/// Article drafts in `XDraftStore`: conversion at save, image checks and
/// copies, header ratio, update/keep/prune, draft → loaded → published.
final class XArticleDraftTests: XCTestCase {
    private var dir: URL!
    private var store: XDraftStore!

    override func setUpWithError() throws {
        TestNamespaceIsolation.activate()
        dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("orc-xarticle-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = XDraftStore(database: try XDraftDatabase(at: dir.appendingPathComponent("xdrafts.sqlite")),
                            library: XDraftLibrary(root: dir.appendingPathComponent("library")))
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: dir)
    }

    /// A real PNG of the given size (the header check reads pixel sizes).
    @discardableResult
    static func png(_ url: URL, width: Int, height: Int) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.02, green: 0.07, blue: 0.12, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(ctx.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    /// `docs/articles/post.md` with `post/a.png`, `post/b.png` and a header.
    private func article(_ body: String? = nil) throws -> (md: URL, header: URL) {
        let folder = dir.appendingPathComponent("docs/articles")
        try Self.png(folder.appendingPathComponent("post/a.png"), width: 160, height: 90)
        try Self.png(folder.appendingPathComponent("post/b.png"), width: 160, height: 90)
        let header = try Self.png(folder.appendingPathComponent("post/thumb.png"), width: 500, height: 200)
        let md = folder.appendingPathComponent("post.md")
        try (body ?? """
        # A Real Title

        > note: header is post/thumb.png

        Hook line with **bold**.

        ![First](post/a.png)

        ## Section

        ```bash
        make install
        ```

        ![Second](post/b.png)

        End.
        """).write(to: md, atomically: true, encoding: .utf8)
        return (md, header)
    }

    private func create(_ input: XArticleInput) throws -> XDraft {
        try store.createArticle(input, creator: XDraftCreator(address: "writer:1234abcd", agentTitle: "writer"), projectRoot: dir.path)
    }

    private func problems(_ body: () throws -> Void) -> [String] {
        do { try body() } catch XDraftError.invalid(let p) { return p } catch { XCTFail("unexpected \(error)") }
        return []
    }

    // MARK: - Create

    func testCreateFromPathConvertsCopiesAndPersists() throws {
        let (md, header) = try article()
        let draft = try create(XArticleInput(markdownPath: "docs/articles/post.md", headerImage: header.path))
        XCTAssertEqual(draft.kind, .article)
        XCTAssertEqual(draft.title, "A Real Title")
        XCTAssertEqual(draft.status, .draft)
        XCTAssertEqual(draft.posts, [])
        let a = try XCTUnwrap(draft.article)
        XCTAssertEqual(a.sourcePath, md.standardizedFileURL.path)
        XCTAssertEqual(a.images.map(\.name), ["a", "b"])
        XCTAssertEqual(a.images.map(\.alt), ["First", "Second"])
        XCTAssertEqual(a.content.counts.imageMarkers, 2)
        XCTAssertEqual(a.content.counts.markdownEntities, 1)
        XCTAssertNotNil(a.header)
        XCTAssertEqual(a.warnings.filter { $0.contains("crops") }, [], "500×200 is 5:2")
        for m in draft.allMedia {
            XCTAssertTrue(FileManager.default.fileExists(atPath: store.library.url(draftID: draft.id, media: m).path))
        }
        // Reopen: the whole article survives the JSON round trip.
        let reopened = XDraftStore(database: try XDraftDatabase(at: dir.appendingPathComponent("xdrafts.sqlite")), library: store.library)
        XCTAssertEqual(try reopened.get(draft.id), draft)
    }

    func testInlineMarkdownResolvesImagesAgainstProjectRoot() throws {
        _ = try article()
        let draft = try create(XArticleInput(title: "Override", markdown: "# Ignored\n\nBody.\n\n![x](docs/articles/post/a.png)"))
        XCTAssertEqual(draft.title, "Override")
        XCTAssertEqual(draft.article?.images.first?.name, "a")
        XCTAssertTrue(draft.article?.warnings.contains { $0.contains("no header image") } ?? false)
    }

    func testEveryProblemIsReportedAtOnce() throws {
        let (_, _) = try article()
        let notes = dir.appendingPathComponent("notes.txt")
        try "x".write(to: notes, atomically: true, encoding: .utf8)
        let p = problems {
            _ = try create(XArticleInput(markdown: "No title here.\n\n![gone](missing/nope.png)\n\nText ![in](a.png) line.",
                                         headerImage: notes.path))
        }
        XCTAssertTrue(p.contains { $0.contains("inside a paragraph") }, "\(p)")
        XCTAssertTrue(p.contains { $0.contains("nope.png") && $0.contains("not found") }, "\(p)")
        XCTAssertTrue(p.contains { $0.contains("needs a title") }, "\(p)")
        XCTAssertTrue(p.contains { $0.contains("header_image") && $0.contains(".txt") }, "\(p)")
        XCTAssertEqual(store.list(), [])
    }

    func testOffRatioHeaderWarns() throws {
        _ = try article()
        let square = try Self.png(dir.appendingPathComponent("square.png"), width: 200, height: 200)
        let draft = try create(XArticleInput(markdown: "# T\n\nBody.", headerImage: square.path))
        XCTAssertTrue(draft.article?.warnings.contains { $0.contains("200×200") && $0.contains("5:2") } ?? false)
    }

    func testOversizedInlineImageIsRefused() throws {
        let big = dir.appendingPathComponent("big.png")
        try Data(count: 6 * 1024 * 1024).write(to: big)
        let p = problems { _ = try create(XArticleInput(markdown: "# T\n\n![big](big.png)")) }
        XCTAssertTrue(p.contains { $0.contains("big.png") && $0.contains("5") }, "\(p)")
    }

    func testPostToolsRefuseArticles() throws {
        XCTAssertFalse(problems {
            _ = try store.create(kind: .article, title: nil, posts: [XDraftPostInput(text: "x")], maxChars: nil,
                                 creator: XDraftCreator(), projectRoot: dir.path)
        }.isEmpty)
    }

    // MARK: - Update

    func testUpdateKeepsUnchangedImagesAndPrunesDropped() throws {
        let (md, header) = try article()
        let draft = try create(XArticleInput(markdownPath: md.path, headerImage: header.path))
        let a = try XCTUnwrap(draft.article)
        let keptA = a.images[0].media
        let droppedB = a.images[1].media

        let updated = try store.updateArticle(draft.id, XArticleInput(markdown: "# New\n\n![First](docs/articles/post/a.png)\n\nOnly a."),
                                              resetProgress: false, projectRoot: dir.path)
        let u = try XCTUnwrap(updated.article)
        XCTAssertEqual(updated.title, "New")
        XCTAssertEqual(u.images.map(\.media), [keptA], "same file → same library copy")
        XCTAssertEqual(u.header, a.header, "nil header_image keeps the header")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.library.url(draftID: draft.id, media: droppedB).path))

        let noHeader = try store.updateArticle(draft.id, XArticleInput(headerImage: ""), resetProgress: false, projectRoot: dir.path)
        XCTAssertNil(noHeader.article?.header)
        XCTAssertEqual(noHeader.article?.markdown, u.markdown, "no markdown keeps the current one")
    }

    // MARK: - Lifecycle

    func testDraftLoadedPublished() throws {
        let (md, _) = try article()
        let draft = try create(XArticleInput(markdownPath: md.path))
        let edit = "https://x.com/compose/articles/edit/1975000000000000000"

        let loaded = try store.markArticle(draft.id, .loaded, url: edit)
        XCTAssertEqual(loaded.status, .loaded)
        XCTAssertEqual(loaded.article?.editURL, edit)

        // Editing a loaded article sends it back to draft, keeping the link.
        let edited = try store.updateArticle(draft.id, XArticleInput(title: "Retitled"), resetProgress: false, projectRoot: dir.path)
        XCTAssertEqual(edited.status, .draft)
        XCTAssertEqual(edited.article?.editURL, edit)

        let published = try store.markArticle(draft.id, .published, url: "https://x.com/i/article/1975000000000000000")
        XCTAssertEqual(published.status, .published)
        XCTAssertEqual(published.article?.publishedURL, "https://x.com/i/article/1975000000000000000")
        XCTAssertEqual(store.list(status: .published).map(\.id), [draft.id])

        XCTAssertTrue(problems { _ = try store.updateArticle(draft.id, XArticleInput(title: "x"), resetProgress: false, projectRoot: dir.path) }
            .contains { $0.contains("published") })
        let reset = try store.updateArticle(draft.id, XArticleInput(title: "Again"), resetProgress: true, projectRoot: dir.path)
        XCTAssertEqual(reset.status, .draft)
        XCTAssertNil(reset.article?.publishedURL)
    }

    func testMediaChunksServeArticleImages() throws {
        let (md, header) = try article()
        let draft = try create(XArticleInput(markdownPath: md.path, headerImage: header.path))
        let h = try XCTUnwrap(draft.article?.header)
        let (media, chunk) = try store.readChunk(draftID: draft.id, mediaID: h.id, offset: 0)
        XCTAssertEqual(media.name, "thumb.png")
        XCTAssertEqual(Int64(chunk.data.count), h.bytes)
        XCTAssertTrue(chunk.done)
    }
}
