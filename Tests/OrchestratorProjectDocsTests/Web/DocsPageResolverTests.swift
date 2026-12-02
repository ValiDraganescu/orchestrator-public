import XCTest
@testable import OrchestratorProjectDocs

/// The page server's path resolution, without WebKit: what is served, and that nothing
/// outside the allow-list ever is.
final class DocsPageResolverTests: XCTestCase {
    private var base: URL!
    private var main: URL!
    private var docs: URL!
    private var root: DocsPageRoot!
    private let projectID = UUID()

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("orc-docs-pages-\(UUID().uuidString)", isDirectory: true)
        main = base.appendingPathComponent("repo", isDirectory: true)
        docs = main.appendingPathComponent("project-docs", isDirectory: true)
        root = DocsPageRoot(mainCheckout: main, docs: docs)
        try write("project-docs/project.md", "---\ntokens: shared/design/tokens.css\nserve: [shared/design]\n---\n# Project\n")
        try write("project-docs/features/x/how-it-works.html", "<html></html>")
        try write("project-docs/features/x/shots/a.png", "png")
        try write("project-docs/knowledge/topic.md", "# Topic\n")
        try write("project-docs/.git", "gitdir: elsewhere\n")
        try write("shared/design/tokens.css", ":root { --color-surface: red; }")
        try write("shared/design/theme.css", "body {}")
        try write("shared/tokens-only.css", "x")
        try write("src/secret.txt", "secret")
        try write(".env", "KEY=1")
        try "outside".write(to: base.appendingPathComponent("outside.txt"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func write(_ path: String, _ text: String) throws {
        let file = main.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func resolve(_ path: String, profile: DocsProfile? = nil) -> DocsPageAnswer {
        DocsPageResolver.resolve(path: path, root: root, profile: profile ?? DocsProfile.load(docs: docs))
    }

    private func served(_ answer: DocsPageAnswer) -> String? {
        if case .file(let url) = answer { return url.path } else { return nil }
    }

    private func canonical(_ path: String) -> String {
        main.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    func testServesTheDocsFolderTheServeFoldersAndTheTokensFile() {
        XCTAssertEqual(served(resolve("project-docs/features/x/how-it-works.html")), canonical("project-docs/features/x/how-it-works.html"))
        XCTAssertEqual(served(resolve("project-docs/features/x/shots/a.png")), canonical("project-docs/features/x/shots/a.png"))
        XCTAssertEqual(served(resolve("shared/design/theme.css")), canonical("shared/design/theme.css"))
        XCTAssertEqual(served(resolve("shared/design/tokens.css")), canonical("shared/design/tokens.css"))
        XCTAssertEqual(resolve("project-docs/features/x/nope.html"), .missing)
        XCTAssertEqual(resolve("project-docs/features/x"), .missing, "a folder is not a page")
    }

    func testTheTokensFileIsServedWithoutItsFolder() {
        let profile = DocsProfile.parse("---\ntokens: shared/tokens-only.css\n---\n")
        XCTAssertEqual(served(resolve("shared/tokens-only.css", profile: profile)), canonical("shared/tokens-only.css"))
        XCTAssertEqual(resolve("shared/design/theme.css", profile: profile), .denied)
    }

    func testNothingOutsideTheAllowListIsServed() {
        XCTAssertEqual(resolve("src/secret.txt"), .denied)
        XCTAssertEqual(resolve(".env"), .denied)
        XCTAssertEqual(resolve("project-docs/.git"), .denied)
        XCTAssertEqual(resolve(""), .denied)
        XCTAssertEqual(resolve("project-docs"), .denied, "the folder itself is not a file in it")
        XCTAssertEqual(resolve("shared/design/theme.css", profile: DocsProfile()), .denied, "no profile, no serve folders")
    }

    func testDotDotNeverLeavesTheAllowedFolders() {
        XCTAssertEqual(resolve("project-docs/../src/secret.txt"), .denied)
        XCTAssertEqual(resolve("project-docs/features/../../../outside.txt"), .denied)
        XCTAssertEqual(resolve("../outside.txt"), .denied)
        XCTAssertEqual(resolve("project-docs/..\\..\\outside.txt"), .denied)
        XCTAssertEqual(resolve("project-docs/features/x/../x/how-it-works.html"), .denied, "a `..` is refused even when it stays inside")
        XCTAssertNil(DocsPageResolver.components(of: "a/../b"))
        XCTAssertNil(DocsPageResolver.components(of: "a/\u{0}b"))
        XCTAssertEqual(DocsPageResolver.components(of: "/a//b/"), ["a", "b"])
    }

    func testSymlinksNeverLeaveTheAllowedFolders() throws {
        let fm = FileManager.default
        try fm.createSymbolicLink(at: docs.appendingPathComponent("escape.txt"), withDestinationURL: base.appendingPathComponent("outside.txt"))
        try fm.createSymbolicLink(at: docs.appendingPathComponent("code"), withDestinationURL: main.appendingPathComponent("src"))
        try fm.createSymbolicLink(at: docs.appendingPathComponent("env"), withDestinationURL: main.appendingPathComponent(".env"))
        try fm.createSymbolicLink(at: docs.appendingPathComponent("alias.md"), withDestinationURL: docs.appendingPathComponent("knowledge/topic.md"))
        XCTAssertEqual(resolve("project-docs/escape.txt"), .denied)
        XCTAssertEqual(resolve("project-docs/code/secret.txt"), .denied)
        XCTAssertEqual(resolve("project-docs/env"), .denied)
        XCTAssertEqual(served(resolve("project-docs/alias.md")), canonical("project-docs/knowledge/topic.md"), "a link that stays inside is fine")
    }

    func testAServeFolderThatLeadsOutOfTheCheckoutIsIgnored() throws {
        try FileManager.default.createSymbolicLink(at: main.appendingPathComponent("linked"), withDestinationURL: base)
        let profile = DocsProfile.parse("---\nserve: [linked]\ntokens: linked/outside.txt\n---\n")
        XCTAssertEqual(resolve("linked/outside.txt", profile: profile), .denied)
        XCTAssertEqual(resolve("project-docs/app/tokens.css", profile: profile), .bundled("tokens.default.css"))
    }

    func testAppAssetsComeFromTheBundle() {
        XCTAssertEqual(resolve("project-docs/app/page.css"), .bundled("page.css"))
        XCTAssertEqual(resolve("app/diagram.js"), .bundled("diagram.js"))
        XCTAssertEqual(resolve("project-docs/app/tokens.default.css"), .bundled("tokens.default.css"))
        XCTAssertEqual(resolve("src/app/page.css"), .bundled("page.css"), "any app/<asset> is the bundle's, wherever it hangs")
        XCTAssertEqual(resolve("project-docs/app/other.css"), .missing)
        for name in DocsPageResolver.bundledAssets {
            XCTAssertNotNil(DocsPageResolver.bundledURL(name), name)
        }
        XCTAssertNil(DocsPageResolver.bundledURL("../Info.plist"))
    }

    func testAppTokensAreTheProfilesElseTheDefaults() {
        XCTAssertEqual(served(resolve("project-docs/app/tokens.css")), canonical("shared/design/tokens.css"))
        XCTAssertEqual(resolve("project-docs/app/tokens.css", profile: DocsProfile()), .bundled("tokens.default.css"))
        let gone = DocsProfile.parse("---\ntokens: shared/design/gone.css\n---\n")
        XCTAssertEqual(resolve("project-docs/app/tokens.css", profile: gone), .bundled("tokens.default.css"))
    }

    func testRepliesCarryStatusAndType() throws {
        let roots = DocsPageRoots()
        func reply(_ path: String, project: UUID? = nil) throws -> DocsPageScheme.Reply {
            DocsPageScheme.reply(to: try XCTUnwrap(DocsPageURL.url(projectID: project ?? projectID, path: path)), roots: roots)
        }
        XCTAssertEqual(try reply("project-docs/knowledge/topic.md").status, 404, "an unknown project serves nothing")
        roots.set(root, for: projectID)
        let page = try reply("project-docs/features/x/how-it-works.html")
        XCTAssertEqual(page.status, 200)
        XCTAssertEqual(page.mimeType, "text/html; charset=utf-8")
        XCTAssertEqual(String(decoding: page.data, as: UTF8.self), "<html></html>")
        XCTAssertEqual(try reply("project-docs/features/x/shots/a.png").mimeType, "image/png")
        let css = try reply("project-docs/app/page.css")
        XCTAssertEqual(css.status, 200)
        XCTAssertEqual(css.mimeType, "text/css; charset=utf-8")
        XCTAssertTrue(String(decoding: css.data, as: UTF8.self).contains(".wrap"))
        XCTAssertEqual(try reply("project-docs/app/diagram.js").mimeType, "text/javascript; charset=utf-8")
        XCTAssertTrue(String(decoding: try reply("project-docs/app/tokens.css").data, as: UTF8.self).contains("red"))
        XCTAssertEqual(try reply("src/secret.txt").status, 403)
        XCTAssertEqual(try reply("project-docs/nope.md").status, 404)
        XCTAssertEqual(try reply("project-docs/knowledge/topic.md", project: UUID()).status, 404)
        XCTAssertEqual(roots.file(for: try XCTUnwrap(DocsPageURL.url(projectID: projectID, path: "project-docs/knowledge/topic.md")))?.path,
                       canonical("project-docs/knowledge/topic.md"))
        XCTAssertNil(roots.file(for: try XCTUnwrap(DocsPageURL.url(projectID: projectID, path: "src/secret.txt"))))
    }

    func testAnEncodedDotDotInAURLIsStillRefused() throws {
        let roots = DocsPageRoots()
        roots.set(root, for: projectID)
        let url = try XCTUnwrap(URL(string: "orc-docs://\(projectID.uuidString.lowercased())/project-docs/%2e%2e/src/secret.txt"))
        XCTAssertNotEqual(DocsPageScheme.reply(to: url, roots: roots).status, 200)
        let plain = try XCTUnwrap(URL(string: "orc-docs://\(projectID.uuidString.lowercased())/project-docs/../src/secret.txt"))
        XCTAssertNotEqual(DocsPageScheme.reply(to: plain, roots: roots).status, 200)
    }
}
