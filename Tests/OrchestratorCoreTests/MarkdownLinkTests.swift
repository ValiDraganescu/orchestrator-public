import XCTest
@testable import OrchestratorCore

final class MarkdownLinkTests: XCTestCase {
    private let dir = "/repo/docs/knowledge"

    func testRelativeFileWithHeading() {
        XCTAssertEqual(MarkdownLink.resolve("glossary.md#cms-admin", relativeTo: dir),
                       .file(path: "/repo/docs/knowledge/glossary.md", anchor: "cms-admin"))
    }

    func testRelativeFileWithoutHeadingAndParentFolders() {
        XCTAssertEqual(MarkdownLink.resolve("../adr/0001%20first.md", relativeTo: dir),
                       .file(path: "/repo/docs/adr/0001 first.md", anchor: nil))
        XCTAssertEqual(MarkdownLink.resolve("./member-security.md?plain=1", relativeTo: dir),
                       .file(path: "/repo/docs/knowledge/member-security.md", anchor: nil))
    }

    func testAnchorOnTheSamePage() {
        XCTAssertEqual(MarkdownLink.resolve("#how-it-works", relativeTo: dir), .anchor("how-it-works"))
        XCTAssertNil(MarkdownLink.resolve("#", relativeTo: dir))
    }

    func testWebAddressesStayExternal() {
        XCTAssertEqual(MarkdownLink.resolve("https://example.com/a#b", relativeTo: dir), .external(URL(string: "https://example.com/a#b")!))
        XCTAssertEqual(MarkdownLink.resolve("mailto:a@b.c", relativeTo: dir), .external(URL(string: "mailto:a@b.c")!))
    }

    func testFileURLAndAbsolutePath() {
        XCTAssertEqual(MarkdownLink.resolve("file:///repo/README.md#setup", relativeTo: nil), .file(path: "/repo/README.md", anchor: "setup"))
        XCTAssertEqual(MarkdownLink.resolve("/repo/README.md", relativeTo: nil), .file(path: "/repo/README.md", anchor: nil))
    }

    func testRelativeLinkWithoutAFileGoesNowhere() {
        XCTAssertNil(MarkdownLink.resolve("glossary.md", relativeTo: nil))
    }
}
