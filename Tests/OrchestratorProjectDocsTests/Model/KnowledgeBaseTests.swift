import XCTest
@testable import OrchestratorProjectDocs

final class KnowledgeBaseTests: XCTestCase {
    private func parse(_ slug: String, _ text: String) -> KnowledgeDocument { KnowledgeDocument.parse(slug: slug, text: text) }

    func testADocumentsTitleFieldsHeadingIDsAndLinksCodeAndExternalLinksIgnored() {
        let d = parse("a", knowledgeText("Alpha **one**", body: "## D4: Retries\n## Two words\nSee [b](b.md#two), [c](./c.md), [ext](https://x.y/z.md), [abs](/r.md), [self](#d4), ![img](pic.png).\n```\n[no](inside.md)\n```\nand `[no](code.md)`\n"))
        XCTAssertEqual([d.title, d.summary, d.area], ["Alpha one", "S.", "dev"])
        XCTAssertEqual(d.headings, ["alpha-one", "d4", "two-words"])
        XCTAssertEqual(d.links.map { [$0.path, $0.anchor] }, [["b.md", "two"], ["./c.md", ""], ["", "d4"]])
        XCTAssertTrue(d.hasFrontMatter)
    }

    func testFrontMatterQuotesBOMAndCRLF() {
        let d = parse("a", "\u{FEFF}---\r\nsummary: \"Quoted: yes.\"\r\narea: 'Deploy'\r\nother: x\r\n---\r\n# Title\r\n\r\nBody\r\n")
        XCTAssertEqual([d.title, d.summary, d.area, d.body], ["Title", "Quoted: yes.", "deploy", "# Title\r\n\r\nBody\r\n"])
        let bare = parse("b", "# No front\n")
        XCTAssertEqual([bare.title, bare.summary, bare.area], ["No front", "", ""])
        XCTAssertFalse(bare.hasFrontMatter)
    }

    func testCheckReportsBrokenLinksAndAnchorsMissingFieldsBadNamesAStaleIndex() {
        let fixture = DocsFixture(self)
        let dir = fixture.docs.appendingPathComponent("knowledge")
        fixture.put("knowledge/real.txt", "x")
        let docs = [
            parse("good", knowledgeText("Good", body: "[bad](bad-ok.md#nope) [gone](missing.md) [file](real.txt) [lost](../lost.txt)")),
            parse("bad-ok", knowledgeText("Bad", body: "## Here\n[good](good.md)")),
            parse("Bad_Name", "# No front\n"),
            parse("lonely", knowledgeText("Lonely", summary: "", area: "")),
        ]
        let result = KnowledgeBase.check(docs, directory: dir, folder: "kb")
        XCTAssertEqual(result.problems.map(\.line), [
            "good.md: links to bad-ok.md#nope, but bad-ok.md has no heading #nope",
            "good.md: links to missing.md, which doesn't exist",
            "good.md: links to ../lost.txt, which doesn't exist",
            "Bad_Name.md: the file name must be kebab-case (a-z, 0-9 and -)",
            "Bad_Name.md: no front matter; start with ---, summary: …, area: …, ---",
            "lonely.md: no summary in the front matter",
            "lonely.md: no area in the front matter",
            "INDEX.md is missing; the app rewrites it with the next docs commit",
        ])
        XCTAssertEqual(result.problems.map(\.kind), [.brokenAnchor, .brokenLink, .brokenLink, .badName, .noFrontMatter, .noSummary, .noArea, .staleIndex])
        XCTAssertEqual(result.warnings.map(\.line), [
            "Bad_Name.md: no links to or from another document; link the documents it relates to",
            "lonely.md: no links to or from another document; link the documents it relates to",
        ])
        XCTAssertEqual(result.problems(of: "good").map(\.message), [
            "links to bad-ok.md#nope, but bad-ok.md has no heading #nope", "links to missing.md, which doesn't exist", "links to ../lost.txt, which doesn't exist",
        ])
        XCTAssertFalse(result.isClean)
        fixture.put("knowledge/INDEX.md", KnowledgeBase.renderIndex(docs, folder: "kb"))
        XCTAssertFalse(KnowledgeBase.check(docs, directory: dir, folder: "kb").problems.contains { $0.kind == .staleIndex })
        fixture.put("knowledge/INDEX.md", "old")
        XCTAssertEqual(KnowledgeBase.check(docs, directory: dir, folder: "kb").problems.last?.line, "INDEX.md is out of date; the app rewrites it with the next docs commit")
    }

    /// A document that links the same missing file twice is one finding, with the count.
    func testTheSameBrokenLinkTwiceIsOneFindingWithACount() {
        let fixture = DocsFixture(self)
        let dir = fixture.docs.appendingPathComponent("knowledge")
        let docs = [
            parse("a", knowledgeText("A", body: "[one](gone.md) and again [two](gone.md), [b](b.md#nope) [b](b.md#nope) [b](b.md#nope), [other](lost.md)")),
            parse("b", knowledgeText("B", body: "[a](a.md) [gone](gone.md)")),
        ]
        fixture.put("knowledge/INDEX.md", KnowledgeBase.renderIndex(docs, folder: "kb"))
        let result = KnowledgeBase.check(docs, directory: dir, folder: "kb")
        XCTAssertEqual(result.problems.map(\.line), [
            "a.md: links to gone.md, which doesn't exist (2 times)",
            "a.md: links to b.md#nope, but b.md has no heading #nope (3 times)",
            "a.md: links to lost.md, which doesn't exist",
            "b.md: links to gone.md, which doesn't exist",
        ])
        XCTAssertEqual(result.problems.map(\.count), [2, 3, 1, 1])
    }

    /// An index the old Node tool wrote (its header names kb.mjs) is no finding: the app
    /// rewrites it on its own. The new header names the docs_* tools.
    func testAnIndexWithTheOldHeaderIsNotAProblemAndTheNewHeaderNamesTheTools() {
        let fixture = DocsFixture(self)
        let dir = fixture.docs.appendingPathComponent("knowledge")
        let docs = [parse("a", knowledgeText("A"))]
        let old = KnowledgeBase.renderIndex(docs, folder: "kb", legacyHeader: true)
        fixture.put("knowledge/INDEX.md", old)
        XCTAssertTrue(KnowledgeBase.check(docs, directory: dir, folder: "kb").isClean)
        let new = KnowledgeBase.renderIndex(docs, folder: "kb")
        XCTAssertNotEqual(new, old)
    }

    func testLinksBothWaysAndTheIndexGroupedByAreaThenTitle() {
        let docs = KnowledgeBase.linked([
            parse("b", knowledgeText("Beta", area: "ops", body: "[a](a.md) [a again](a.md#x)")),
            parse("a", knowledgeText("Alpha", summary: "First.")),
            parse("c", knowledgeText("Gamma", area: "dev")),
        ])
        XCTAssertEqual(docs[0].linksTo, ["a"])
        XCTAssertEqual(docs[1].linkedFrom, ["b"])
        XCTAssertEqual(docs[0].linkedFrom, [])
        XCTAssertEqual(KnowledgeBase.renderIndex(docs, folder: "docs/knowledge"), """
        # Knowledge base

        Every document is in `docs/knowledge/`, one topic each. Read the ones your task touches before you start; search the rest with the `docs_kb_search` tool and read one with `docs_kb_show`.

        Generated by the Orchestrator from each document's title, `summary` and `area`, before each docs commit. Don't edit it by hand.

        ## dev

        - [Alpha](a.md): First.
        - [Gamma](c.md): S.

        ## ops

        - [Beta](b.md): S.

        """)
    }

    func testAnEmptyIndexAndDocumentsWithoutAnAreaOrTitle() {
        XCTAssertTrue(KnowledgeBase.renderIndex([], folder: "kb").hasSuffix("Don't edit it by hand.\n\nNo documents yet.\n"))
        let index = KnowledgeBase.renderIndex([parse("no-title", "---\nsummary: Sum.\n---\nbody\n")], folder: "kb")
        XCTAssertTrue(index.hasSuffix("\n## other\n\n- [no-title](no-title.md): Sum.\n"), index)
    }

    func testSearchNeedsEveryWordAndRanksTheTitleOverTheBody() {
        let docs = [
            parse("body-only", knowledgeText("Other", body: "deploy retries happen here")),
            parse("deploy-retries", knowledgeText("Deploy retries", body: "How it works.")),
            parse("deploy-only", knowledgeText("Deploy", body: "nothing else")),
        ]
        let hits = KnowledgeBase.search(docs, query: "deploy RETRIES")
        XCTAssertEqual(hits.map(\.slug), ["deploy-retries", "body-only"])
        XCTAssertEqual(hits[1].line, "deploy retries happen here")
        XCTAssertEqual(KnowledgeBase.search(docs, query: " "), [])
        XCTAssertEqual(KnowledgeBase.search(docs, query: "deploy", limit: 1).map(\.slug), ["deploy-only"])
    }

    func testSearchLineLosesItsListMarkAndIsCutAt160() {
        let long = String(repeating: "word ", count: 40)
        let docs = [parse("a", knowledgeText("A", body: "- **bold** [link](x.md) needle\n")), parse("b", knowledgeText("B", body: "1. needle \(long)\n"))]
        let hits = KnowledgeBase.search(docs, query: "needle")
        XCTAssertEqual(hits.first { $0.slug == "a" }?.line, "bold link needle")
        let cut = hits.first { $0.slug == "b" }?.line ?? ""
        XCTAssertEqual(cut.count, 160)
        XCTAssertTrue(cut.hasPrefix("needle word") && cut.hasSuffix("…"), cut)
    }

    // The Node test "kb.mjs: new writes a document and the index, check passes, search and show find it".
    func testNewWritesADocumentAndTheIndexCheckPassesSearchAndShowFindIt() throws {
        let fixture = DocsFixture(self)
        let kb = KnowledgeBase(docs: fixture.docs)
        XCTAssertEqual(kb.folderLabel, "docs/knowledge")
        XCTAssertEqual(kb.documents(), [])
        XCTAssertNil(kb.show("d1-limits"))
        try kb.writeIndex()
        XCTAssertTrue(kb.check().isClean)

        let created = try kb.new(slug: "d1-limits", title: "D1 limits", summary: "How big a D1 batch can be.", area: "Platform")
        XCTAssertEqual(created.closeMatches, [])
        XCTAssertEqual(fixture.read("knowledge/d1-limits.md"), "---\nsummary: How big a D1 batch can be.\narea: platform\n---\n# D1 limits\n\n")
        XCTAssertThrowsError(try kb.new(slug: "d1-limits", title: "Again", summary: "x", area: "y")) { XCTAssertEqual($0 as? DocsModelError, .documentExists("d1-limits")) }
        XCTAssertThrowsError(try kb.new(slug: "Bad Name", title: "x", summary: "y", area: "z")) { XCTAssertEqual($0 as? DocsModelError, .invalidSlug("Bad Name")) }
        XCTAssertThrowsError(try kb.new(slug: "empty", title: "x", summary: " ", area: "z")) { XCTAssertEqual($0 as? DocsModelError, .missingField("summary")) }
        XCTAssertFalse(fixture.exists("knowledge/empty.md"))

        XCTAssertEqual(try kb.new(slug: "deployer", title: "D1 batch limits", summary: "How Sites deploy.", area: "deploy").closeMatches, ["d1-limits"])
        fixture.put("knowledge/deployer.md", try XCTUnwrap(fixture.read("knowledge/deployer.md")) + "Batches follow the [D1 limits](d1-limits.md).\n\n\n")
        XCTAssertTrue(try XCTUnwrap(fixture.read("knowledge/INDEX.md")).contains("## platform\n\n- [D1 limits](d1-limits.md): How big a D1 batch can be.\n"))
        let clean = kb.check()
        XCTAssertEqual(clean.problems, [])
        XCTAssertEqual(clean.warnings, [])
        XCTAssertEqual(kb.documents().map(\.slug), ["d1-limits", "deployer"])
        XCTAssertNotNil(kb.documents()[0].modified)

        let hit = try XCTUnwrap(kb.search("batch").first { $0.slug == "d1-limits" })
        XCTAssertEqual([hit.slug, hit.area, hit.title], ["d1-limits", "platform", "D1 limits"])

        let shown = try XCTUnwrap(kb.show("d1-limits.md"))
        XCTAssertEqual(shown.linkedFrom, [.init(slug: "deployer", title: "D1 batch limits")])
        XCTAssertEqual(shown.text, "---\nsummary: How big a D1 batch can be.\narea: platform\n---\n# D1 limits")
        XCTAssertEqual(kb.show("deployer")?.text.hasSuffix("(d1-limits.md)."), true)
        XCTAssertEqual(kb.show("deployer")?.document.linksTo, ["d1-limits"])

        fixture.put("knowledge/deployer.md", try XCTUnwrap(fixture.read("knowledge/deployer.md")).replacingOccurrences(of: "How Sites deploy.", with: "Changed."))
        XCTAssertEqual(kb.check().problems.map(\.line), ["INDEX.md is out of date; the app rewrites it with the next docs commit"])
        try kb.writeIndex()
        XCTAssertTrue(kb.check().isClean)
        XCTAssertEqual(fixture.read("knowledge/INDEX.md"), kb.renderIndex())
    }

    func testTheIndexAndHiddenFilesAreNotDocuments() {
        let fixture = DocsFixture(self)
        fixture.put("knowledge/a.md", knowledgeText("A"))
        fixture.put("knowledge/INDEX.md", "# Knowledge base\n")
        fixture.put("knowledge/.draft.md", "x")
        fixture.put("knowledge/notes.txt", "x")
        XCTAssertEqual(KnowledgeBase(docs: fixture.docs).documents().map(\.slug), ["a"])
    }

    func testSlugs() {
        for slug in ["a", "d1-limits", "a-b-c"] { XCTAssertTrue(KnowledgeBase.isValidSlug(slug), slug) }
        for slug in ["", "-a", "a-", "a--b", "A", "a_b", "a/b", "a.md"] { XCTAssertFalse(KnowledgeBase.isValidSlug(slug), slug) }
    }
}
