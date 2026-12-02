import XCTest
@testable import OrchestratorCore

/// Lists as notes write them: items apart by blank lines stay one list, a numbered list keeps
/// its first number, indented items nest, `- []` is a plain bullet (not task syntax).
final class MarkdownListsTests: XCTestCase {
    func testLooseNumberedListKeepsItsStartAndNestedItemsNest() {
        let html = MarkdownRenderer.renderBody("- [] waiting\n\n- [] monitoring\n\n3. three\n\n4. four\n\n7\n\n- a\n  - b\n    - c\n- [x] done")
        XCTAssertEqual(html.components(separatedBy: "<ol").count - 1, 1)
        XCTAssertTrue(html.contains("<ol start=\"3\">\n  <li>three</li>\n  <li>four</li>\n</ol>"), html)
        XCTAssertTrue(html.contains("<li>[] waiting</li>\n  <li>[] monitoring</li>"), html)
        XCTAssertTrue(html.contains("<p>7</p>"), html)
        XCTAssertTrue(html.contains("<li>a\n<ul>\n  <li>b\n<ul>\n  <li>c</li>\n</ul>\n</li>\n</ul>\n</li>"), html)
        XCTAssertTrue(html.contains("<li class=\"task\"><input type=\"checkbox\" disabled checked/> done</li>"), html)
    }

    func testImagesKeepTheirAddressAsWritten() {
        XCTAssertEqual(MarkdownRenderer.renderBody("![Monitor *1*](<shot 1.png>)"),
                       "<p><img src=\"shot 1.png\" alt=\"Monitor *1*\" loading=\"lazy\"></p>\n")
        XCTAssertEqual(MarkdownRenderer.renderBody("`![x](y.png)`"), "<p><code>![x](y.png)</code></p>\n")
    }
}
