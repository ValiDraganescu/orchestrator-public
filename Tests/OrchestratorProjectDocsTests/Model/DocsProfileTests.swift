import XCTest
@testable import OrchestratorProjectDocs

final class DocsProfileTests: XCTestCase {
    func testFullFrontMatterReadsEveryKey() {
        let p = DocsProfile.parse("---\nfeatures: docs/features   # where they live\ntokens: 'shared/design/tokens.css'\nserve: [docs, \"shared/design\"]\nport: 3699\ntree: tools/tree.mjs\n---\n## Gate\n")
        XCTAssertEqual(p, DocsProfile(tokens: "shared/design/tokens.css", serve: ["docs", "shared/design"], tree: "tools/tree.mjs", exists: true, warnings: []))
        let root = URL(fileURLWithPath: "/p")
        XCTAssertEqual(p.tokensURL(mainCheckout: root)?.path, "/p/shared/design/tokens.css")
        XCTAssertEqual(p.serveURLs(mainCheckout: root).map(\.path), ["/p/docs", "/p/shared/design"])
        XCTAssertEqual(p.treeURL(mainCheckout: root)?.path, "/p/tools/tree.mjs")
    }

    func testAbsentFileGivesTheDefaults() {
        XCTAssertEqual(DocsProfile.parse(nil), DocsProfile(tokens: nil, serve: [], tree: nil, exists: false, warnings: []))
        XCTAssertEqual(DocsProfile.load(docs: DocsFixture(self).docs), DocsProfile())
    }

    func testLoadReadsProjectMd() {
        let fixture = DocsFixture(self)
        fixture.put("project.md", "---\ntokens: design/tokens.css\nserve: design\n---\n# Profile\n")
        let p = DocsProfile.load(docs: fixture.docs)
        XCTAssertEqual([p.tokens ?? "", p.serve.joined(separator: ",")], ["design/tokens.css", "design"])
        XCTAssertTrue(p.exists)
    }

    func testProseWithoutFrontMatterKeepsTheDefaultsSilently() {
        let p = DocsProfile.parse("# Profile\n\n## Gate\nnone found\n")
        XCTAssertNil(p.tokens)
        XCTAssertEqual(p.warnings, [])
        XCTAssertTrue(p.exists)
    }

    func testUnclosedFrontMatterFallsBackWithAWarning() {
        let p = DocsProfile.parse("---\ntokens: a/tokens.css\n## Gate\n")
        XCTAssertNil(p.tokens)
        XCTAssertEqual(p.warnings, ["project.md: the front matter has no closing ---; using the defaults"])
    }

    func testMalformedLinesUnknownKeysAndBadValuesAreDroppedOneByOne() {
        let p = DocsProfile.parse("---\ntokens docs/tokens.css\ncolour: blue\nport: eighty\ntokens: /etc/tokens.css\nserve: [docs, ../outside]\ntree: a/../../x.mjs\n---\n")
        XCTAssertNil(p.tokens)
        XCTAssertNil(p.tree)
        XCTAssertEqual(p.serve, ["docs"])
        XCTAssertEqual(p.warnings, [
            "project.md line 2: not \"key: value\"; ignored",
            "project.md: unknown key colour; ignored",
            "project.md: tokens must be a path relative to the project root; ignored",
            "project.md: serve points outside the project; ignored",
            "project.md: tree points outside the project; ignored",
        ])
    }

    func testPathsAreNormalisedInsideTheCheckout() {
        let p = DocsProfile.parse("---\ntokens: ./a/b/../tokens.css\nserve: [a//b/, .]\n---\n")
        XCTAssertEqual(p.tokens, "a/tokens.css")
        XCTAssertEqual(p.serve, ["a/b", ""])
        XCTAssertEqual(p.serveURLs(mainCheckout: URL(fileURLWithPath: "/p")).map(\.path), ["/p/a/b", "/p"])
        XCTAssertEqual(p.warnings, [])
    }
}
