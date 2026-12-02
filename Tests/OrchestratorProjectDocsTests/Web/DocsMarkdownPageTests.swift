import XCTest
@testable import OrchestratorProjectDocs

final class DocsMarkdownPageTests: XCTestCase {
    func testHeadingsGetTheIdsTheDocsLinkTo() {
        let markdown = """
        # Title

        ## D4: Retries are capped

        ### Two words, `code` and **bold**

        ## D4: A second one keeps no id
        """
        let body = DocsMarkdownPage.body(markdown: markdown)
        XCTAssertTrue(body.contains("<h1 id=\"title\">Title</h1>"), body)
        XCTAssertTrue(body.contains("<h2 id=\"d4\">D4: Retries are capped</h2>"), body)
        XCTAssertTrue(body.contains("<h3 id=\"two-words-code-and-bold\">"), body)
        XCTAssertEqual(body.components(separatedBy: "id=\"d4\"").count, 2, "one element per id")
        // The knowledge base records the same ids, so `check()` and the page agree on an anchor.
        let document = KnowledgeDocument.parse(slug: "x", text: markdown)
        XCTAssertEqual(document.headings, ["title", "d4", "two-words-code-and-bold", "d4"])
        for id in Set(document.headings) {
            XCTAssertTrue(body.contains("id=\"\(id)\""), id)
        }
    }

    func testAHeadingWithCodeHasOneIdOnThePageAndInTheCheck() throws {
        let markdown = """
        ---
        summary: One sentence.
        area: docs
        ---
        # Profile

        ## The `serve` key

        ## `tokens`

        ### [Linked](other.md) and *emphasis* with `a_b`

        ```
        ## Not a heading `x`
        ```

        See [the serve key](#the-serve-key), [tokens](#tokens) and [the last](#linked-and-emphasis-with-ab).
        """
        let document = KnowledgeDocument.parse(slug: "profile", text: markdown)
        XCTAssertEqual(document.headings, ["profile", "the-serve-key", "tokens", "linked-and-emphasis-with-ab"])
        let body = DocsMarkdownPage.body(markdown: markdown)
        let ids = try NSRegularExpression(pattern: #"<h[1-6] id="([^"]+)""#)
            .matches(in: body, range: NSRange(location: 0, length: (body as NSString).length))
            .map { (body as NSString).substring(with: $0.range(at: 1)) }
        XCTAssertEqual(ids, document.headings, "the page's ids are the ones the check knows")
        // So a link to a heading with code is one `check()` finds.
        let anchors = document.links.map(\.anchor).filter { !$0.isEmpty }
        XCTAssertEqual(anchors, ["the-serve-key", "tokens", "linked-and-emphasis-with-ab"])
        for anchor in anchors { XCTAssertTrue(document.headings.contains(anchor), anchor) }
    }

    func testFrontMatterIsLeftOut() {
        let markdown = "---\nsummary: One sentence.\narea: deploy\n---\n# Title\n\nBody.\n"
        let body = DocsMarkdownPage.body(markdown: markdown)
        XCTAssertFalse(body.contains("summary"))
        XCTAssertTrue(body.contains("<h1 id=\"title\">Title</h1>"))
        XCTAssertTrue(DocsMarkdownPage.body(markdown: markdown, stripsFrontMatter: false).contains("summary"))
        XCTAssertEqual(DocsMarkdownPage.withoutFrontMatter("# No front matter\n---\nx"), "# No front matter\n---\nx")
    }

    func testImagesBecomeImgWithTheirRelativeSource() {
        let body = DocsMarkdownPage.body(markdown: "Before ![Bots tab, 1440 px](shots/t13/bots-1440.png) after\n\n`![not](an-image.png)`\n")
        XCTAssertTrue(body.contains("<img src=\"shots/t13/bots-1440.png\" alt=\"Bots tab, 1440 px\" loading=\"lazy\">"), body)
        XCTAssertFalse(body.contains("<img src=\"an-image.png\""), body)
        XCTAssertFalse(body.contains("ORCDOCS"), body)
    }

    func testInlineSVGAndRawBlocksPassThrough() {
        let markdown = """
        Intro.

        <svg viewBox="0 0 10 10">

          <rect width="10" height="10"/>
        </svg>

        <details>
        <summary>More</summary>

        Hidden text.
        </details>

        <!-- a template note
        over two lines -->

        After, with a <b>tag</b> in text.
        """
        let body = DocsMarkdownPage.body(markdown: markdown)
        XCTAssertTrue(body.contains("<svg viewBox=\"0 0 10 10\">"), body)
        XCTAssertTrue(body.contains("<rect width=\"10\" height=\"10\"/>"), body)
        XCTAssertFalse(body.contains("<p><svg"), body)
        XCTAssertTrue(body.contains("<summary>More</summary>"), body)
        XCTAssertFalse(body.contains("template note"), body)
        XCTAssertTrue(body.contains("&lt;b&gt;tag&lt;/b&gt;"), "HTML inside a paragraph stays text")
        XCTAssertFalse(body.contains("ORCDOCS"), body)
    }

    func testCodeFencesAreLeftAlone() {
        let body = DocsMarkdownPage.body(markdown: "```\n<svg>\n![a](b.png)\n## not a heading\n```\n")
        XCTAssertTrue(body.contains("&lt;svg&gt;"), body)
        XCTAssertTrue(body.contains("![a](b.png)"), body)
        XCTAssertFalse(body.contains("<h2"), body)
    }

    func testLinksKeepTheirRelativeTargets() {
        let body = DocsMarkdownPage.body(markdown: "See [the site](glossary.md#site) and [v5](../features/audit/verified/v5.md).")
        XCTAssertTrue(body.contains("<a href=\"glossary.md#site\">the site</a>"), body)
        XCTAssertTrue(body.contains("<a href=\"../features/audit/verified/v5.md\">v5</a>"), body)
    }

    func testThePageLinksTheTokensAndCarriesTheTheme() {
        let page = DocsMarkdownPage.html(markdown: "# T", theme: "dark")
        XCTAssertTrue(page.contains("<html lang=\"en\" data-theme=\"dark\">"))
        XCTAssertTrue(page.contains("href=\"/app/tokens.css\""))
        XCTAssertTrue(page.contains("<article class=\"md\">"))
        XCTAssertTrue(DocsMarkdownPage.notice("a <b> is not there yet.").contains("<p class=\"muted\">a &lt;b&gt; is not there yet.</p>"))
    }
}
