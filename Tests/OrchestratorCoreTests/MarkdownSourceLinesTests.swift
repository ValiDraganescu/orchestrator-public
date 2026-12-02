import XCTest
@testable import OrchestratorCore

/// The side-by-side preview scrolls by `data-line`: every block and list
/// item must name the source line it starts on.
final class MarkdownSourceLinesTests: XCTestCase {
    func testBlocksAndItemsCarryTheirSourceLine() {
        let markdown = """
            # Title

            A paragraph
            over two lines.

            ```sh
            make install
            ```

            - one
            - two

            1. first
            > quoted
            ---
            | a | b |
            |---|---|
            | 1 | 2 |
            """
        let html = MarkdownRenderer.renderBody(markdown, sourceLines: true)
        XCTAssertTrue(html.contains("<h1 data-line=\"1\">Title</h1>"))
        XCTAssertTrue(html.contains("<p data-line=\"3\">A paragraph over two lines.</p>"))
        XCTAssertTrue(html.contains("<pre data-line=\"6\">"))
        XCTAssertTrue(html.contains("<li data-line=\"10\">one</li>"))
        XCTAssertTrue(html.contains("<li data-line=\"11\">two</li>"))
        XCTAssertTrue(html.contains("<li data-line=\"13\">first</li>"))
        XCTAssertTrue(html.contains("<blockquote data-line=\"14\">"))
        XCTAssertTrue(html.contains("<hr data-line=\"15\"/>"))
        XCTAssertTrue(html.contains("<table data-line=\"16\">"))
    }

    func testPlainRenderIsUnchanged() {
        let html = MarkdownRenderer.render("# Hi\n\ntext")
        XCTAssertTrue(html.contains("<h1>Hi</h1>"))
        XCTAssertTrue(html.contains("<p>text</p>"))
        XCTAssertFalse(html.contains("data-line"))
    }
}
