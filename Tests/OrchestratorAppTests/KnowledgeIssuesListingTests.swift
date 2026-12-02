import OrchestratorProjectDocs
import XCTest
@testable import Orchestrator

/// The view models of Library ▸ Knowledge and Library ▸ Issues.
final class KnowledgeIssuesListingTests: XCTestCase {
    // MARK: Knowledge

    private func knowledge() throws -> (docs: URL, snapshot: KnowledgeSnapshot) {
        let docs = FileManager.default.temporaryDirectory.appendingPathComponent("orc-kb-listing-\(UUID().uuidString.prefix(8))/project-docs")
        let folder = docs.appendingPathComponent("knowledge")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = [
            "deploy.md": "---\nsummary: How a release goes out.\narea: ops\n---\n# Deploying\n\nRun the gate, then [roll back](rollback.md) if it fails. See [the old page](gone.md) and [a file](../features/none/feature.md).\n",
            "rollback.md": "---\nsummary: Undo a <bad> release.\narea: ops\n---\n# Rolling back\n\nSee [deploying](deploy.md).\n",
            "glossary.md": "---\nsummary: Words we use.\n---\n# Glossary\n\nA worker deploys. See [deploying](deploy.md).\n",
            "alone.md": "---\nsummary: Nothing links here.\narea: misc\n---\n# Alone\n",
        ]
        for (name, text) in files { try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        addTeardownBlock { try? FileManager.default.removeItem(at: docs.deletingLastPathComponent()) }
        return (docs, KnowledgeSnapshot.load(docs: docs))
    }

    /// SwiftUI compares the snapshot every view holds on every update. Comparing it by its
    /// documents froze the main thread for 6 s per agent edit (2026-11-17), so it compares by
    /// load, and a document's body is native text (bytes, not Unicode normalisation).
    func testComparingSnapshotsDoesNotReadTheDocuments() throws {
        let docs = FileManager.default.temporaryDirectory.appendingPathComponent("orc-kb-equal-\(UUID().uuidString.prefix(8))/project-docs")
        let folder = docs.appendingPathComponent("knowledge")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: docs.deletingLastPathComponent()) }
        let paragraph = String(repeating: "Ăsta e un rând despre ș și ț, with plain words too. ", count: 800)
        for index in 0..<60 {
            try "---\nsummary: Document \(index).\narea: a\(index % 4)\n---\n# Document \(index)\n\n\(paragraph)\n"
                .write(to: folder.appendingPathComponent("doc-\(index).md"), atomically: true, encoding: .utf8)
        }
        let first = KnowledgeSnapshot.load(docs: docs)
        let second = KnowledgeSnapshot.load(docs: docs)
        let start = Date()
        for _ in 0..<1000 { XCTAssertFalse(first == second) }
        XCTAssertTrue(first == first)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.05)

        let one = try XCTUnwrap(first.document("doc-1")), again = try XCTUnwrap(second.document("doc-1"))
        let compare = Date()
        for _ in 0..<20 { XCTAssertEqual(one, again) }
        XCTAssertLessThan(Date().timeIntervalSince(compare), 0.05, "a body compares as bytes")
    }

    func testAreasGroupTheDocumentsByTitleAndFold() throws {
        let snapshot = try knowledge().snapshot
        XCTAssertEqual(snapshot.areas.map(\.name), ["misc", "ops", "other"])
        XCTAssertEqual(snapshot.areas[1].slugs, ["deploy", "rollback"])
        XCTAssertEqual(snapshot.rows(collapsed: ["misc", "other"]), [
            .area(name: "misc", count: 1, isOpen: false),
            .area(name: "ops", count: 2, isOpen: true),
            .document(slug: "deploy", title: "Deploying", problems: 2),
            .document(slug: "rollback", title: "Rolling back", problems: 0),
            .area(name: "other", count: 1, isOpen: false),
        ])
    }

    func testProblemsAndDeadLinksComeFromTheCheck() throws {
        let snapshot = try knowledge().snapshot
        XCTAssertEqual(snapshot.brokenLinks, ["deploy": ["gone.md", "../features/none/feature.md"]])
        XCTAssertEqual(snapshot.problemCounts["deploy"], 2)
        XCTAssertEqual(snapshot.problemCounts["glossary"], 1, "no area")
        XCTAssertEqual(snapshot.warnings.map(\.file), ["alone.md"])
        let index = try XCTUnwrap(snapshot.problems.first { $0.kind == .staleIndex })
        XCTAssertNil(snapshot.slug(of: index), "INDEX.md is not a document to open")
        XCTAssertEqual(snapshot.slug(of: snapshot.warnings[0]), "alone")
    }

    func testSearchRowsCarryTheMatchingLine() throws {
        let snapshot = try knowledge().snapshot
        XCTAssertEqual(snapshot.hits("worker"), [.hit(slug: "glossary", title: "Glossary", area: "other", line: "A worker deploys. See deploying.")])
        XCTAssertEqual(snapshot.hits("deploying").first?.id, "hit:deploy")
        XCTAssertEqual(snapshot.hits("nothing-like-this"), [])
    }

    func testThePageStrikesDeadLinksAndListsWhatLinksHere() throws {
        let snapshot = try knowledge().snapshot
        let page = snapshot.pageMarkdown(of: try XCTUnwrap(snapshot.document("deploy")))
        XCTAssertTrue(page.hasPrefix("# Deploying"), "the body, without the front matter")
        XCTAssertTrue(page.contains(#".md a[href="../features/none/feature.md"], .md a[href="gone.md"] { text-decoration: line-through;"#))
        XCTAssertFalse(page.contains(#"a[href="rollback.md"],"#), "a live link is left alone")
        XCTAssertTrue(page.contains(#"<h2>Linked from</h2><ul><li><a href="glossary.md">Glossary</a> <span class="muted">Words we use.</span></li>"#))
        XCTAssertTrue(page.contains(#"<a href="rollback.md">Rolling back</a> <span class="muted">Undo a &lt;bad&gt; release.</span>"#))
        // The block reaches the rendered page as it is: one raw HTML block after the body.
        let html = DocsMarkdownPage.body(markdown: page, stripsFrontMatter: false)
        XCTAssertTrue(html.contains(#"<div class="backlinks"><style>.md > h1:first-of-type { display: none; }"#))
        XCTAssertTrue(html.contains(#"<a href="gone.md">the old page</a>"#), "the selector matches the link as rendered")

        let alone = snapshot.pageMarkdown(of: try XCTUnwrap(snapshot.document("alone")))
        XCTAssertFalse(alone.contains("line-through"))
    }

    // MARK: Issues

    private static let table = """
    | State | Task | Worker | Needs | Done when | Tags |
    |---|---|---|---|---|---|
    | To do | **b-note** · A note (Note, CMS) | — | audit | It reads right. | `severity:note` `system:cms` `type:bug` |
    | In review | **a-major** · A major thing (Major, Manager, sign-in) | w | audit | It works. | `severity:major` `system:manager` `type:bug` `needs-clarification` |
    | To do | **c-minor** · A minor thing (Minor, CMS) | — | audit | Done. | `severity:minor` `system:cms` `type:docs` |
    | To do | **d-major** · Another major (Major, CMS) | — | audit | Done. | `severity:major` `system:cms` `type:docs` |
    """

    func testListingFiltersSortsAndCounts() {
        let rows = IssueTracker.parseTable(Self.table)
        let all = IssuesListing.make(rows, tags: [], query: "", sort: .table)
        XCTAssertEqual(all.rows.map(\.id), ["b-note", "a-major", "c-minor", "d-major"])
        XCTAssertEqual(all.total, 4)
        XCTAssertEqual(all.severities, [.init(severity: "Major", count: 2), .init(severity: "Minor", count: 1), .init(severity: "Note", count: 1)])
        XCTAssertEqual(all.groups.map(\.name), ["severity", "flag", "system", "type"])
        XCTAssertEqual(all.groups[0].tags.map(\.value), ["major", "minor", "note"])
        XCTAssertEqual(all.groups[0].tags.map(\.count), [2, 1, 1])
        XCTAssertTrue(all.hasTags)

        // OR within a group, AND across groups.
        let filtered = IssuesListing.make(rows, tags: ["severity:major", "severity:minor", "system:cms"], query: "", sort: .table)
        XCTAssertEqual(filtered.rows.map(\.id), ["c-minor", "d-major"])
        XCTAssertEqual(filtered.total, 4)
        XCTAssertEqual(filtered.groups[0].tags.map(\.isOn), [true, true, false])
        XCTAssertEqual(filtered.groups[0].tags.map(\.count), [2, 1, 1], "the counts are the view's, not the filter's")

        XCTAssertEqual(IssuesListing.make(rows, tags: [], query: "SIGN-in manager", sort: .table).rows.map(\.id), ["a-major"])
        XCTAssertEqual(IssuesListing.make(rows, tags: [], query: "", sort: .idAscending).rows.map(\.id), ["a-major", "b-note", "c-minor", "d-major"])
        XCTAssertEqual(IssuesListing.make(rows, tags: [], query: "", sort: .idDescending).rows.first?.id, "d-major")
        XCTAssertEqual(IssuesListing.make(rows, tags: [], query: "", sort: .severityDescending).rows.map(\.id),
                       ["a-major", "d-major", "c-minor", "b-note"], "Major first; ties keep the file's order")
        XCTAssertEqual(IssuesListing.make(rows, tags: [], query: "", sort: .severityAscending).rows.map(\.id),
                       ["b-note", "c-minor", "a-major", "d-major"])
    }

    func testATagNoRowCarriesStaysSoItCanBeSwitchedOff() {
        let rows = IssueTracker.parseTable(Self.table)
        let listing = IssuesListing.make(rows, tags: ["topic:gone", "severity:question"], query: "", sort: .table)
        XCTAssertEqual(listing.rows, [])
        XCTAssertEqual(listing.groups.last, .init(name: "topic", tags: [.init(tag: "topic:gone", value: "gone", count: 0, isOn: true)]))
        XCTAssertEqual(listing.groups[0].tags.last, .init(tag: "severity:question", value: "question", count: 0, isOn: true))
        XCTAssertEqual(IssuesListing.toggling("topic:gone", in: ["topic:gone", "severity:question"]), ["severity:question"])
        XCTAssertEqual(IssuesListing.toggling("type:bug", in: ["severity:question"]), ["severity:question", "type:bug"])
    }

    func testSnapshotFindsRowsAndThreadsInAnyCase() {
        let rows = IssueTracker.parseTable(Self.table)
        let threads = IssueThread.parse("## a-major: A major thing\n\n**Task** a-major · **Status** Open\n\nText.\n\n## Gone-Row: Closed\n\nDone.\n")
        let snapshot = IssuesSnapshot(open: Array(rows.prefix(2)), archive: Array(rows.suffix(2)), threads: threads)
        XCTAssertEqual(snapshot.thread("A-Major")?.title, "A major thing")
        XCTAssertNotNil(snapshot.thread("gone-row"))
        XCTAssertNil(snapshot.thread("b-note"))
        XCTAssertEqual(snapshot.row("A-MAJOR")?.isArchived, false)
        XCTAssertEqual(snapshot.row("d-major")?.isArchived, true)
        XCTAssertNil(snapshot.row("nope"))
    }

    func testColumnsGiveWayToTheWidth() {
        XCTAssertEqual(IssueColumn.fitting(0, hasTags: true), IssueColumn.allCases, "not measured yet")
        XCTAssertEqual(IssueColumn.fitting(1400, hasTags: true), IssueColumn.allCases)
        XCTAssertEqual(IssueColumn.fitting(1400, hasTags: false), [.id, .title, .severity, .area, .state])
        XCTAssertEqual(IssueColumn.fitting(900, hasTags: true), [.id, .title, .severity, .area, .state])
        XCTAssertEqual(IssueColumn.fitting(640, hasTags: true), [.id, .title, .severity, .state])
        XCTAssertEqual(IssueColumn.fitting(420, hasTags: true), [.title, .severity])
        XCTAssertEqual(IssueColumn.fitting(100, hasTags: true), [.title, .severity], "the title and the severity always stay")
    }
}
