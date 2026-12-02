import XCTest
@testable import OrchestratorProjectDocs

final class DocsLinkTests: XCTestCase {
    private let id = UUID(uuidString: "0A1B2C3D-0000-4000-8000-00000000ABCD")!

    func testURLsRoundTrip() throws {
        let url = try XCTUnwrap(DocsPageURL.url(projectID: id, path: "project-docs/knowledge/a b.md", anchor: "d4"))
        XCTAssertEqual(url.absoluteString, "orc-docs://0a1b2c3d-0000-4000-8000-00000000abcd/project-docs/knowledge/a%20b.md#d4")
        let link = try XCTUnwrap(DocsPageURL.parse(url))
        XCTAssertEqual(link, DocsLink(projectID: id, path: "project-docs/knowledge/a b.md", anchor: "d4"))
        XCTAssertEqual(link.url, url)
        XCTAssertNil(DocsPageURL.parse(URL(string: "https://example.com/x")!))
        XCTAssertNil(DocsPageURL.parse(URL(string: "orc-docs://not-a-uuid/x")!))
    }

    func testAFileURLBecomesAPageURLOnlyInsideTheCheckout() throws {
        let main = URL(fileURLWithPath: "/tmp/orc-docs-link-test/repo", isDirectory: true)
        let inside = main.appendingPathComponent("project-docs/features/x/feature.md")
        XCTAssertEqual(DocsPageURL.url(projectID: id, mainCheckout: main, file: inside)?.path, "/project-docs/features/x/feature.md")
        XCTAssertNil(DocsPageURL.url(projectID: id, mainCheckout: main, file: URL(fileURLWithPath: "/tmp/orc-docs-link-test/other.md")))
    }

    func testSameDocumentIgnoresTheAnchor() throws {
        let a = try XCTUnwrap(DocsPageURL.url(projectID: id, path: "project-docs/knowledge/glossary.md"))
        let b = try XCTUnwrap(DocsPageURL.url(projectID: id, path: "project-docs/knowledge/glossary.md", anchor: "site"))
        let c = try XCTUnwrap(DocsPageURL.url(projectID: id, path: "project-docs/knowledge/other.md"))
        XCTAssertTrue(DocsPageURL.sameDocument(a, b))
        XCTAssertFalse(DocsPageURL.sameDocument(a, c))
        XCTAssertFalse(DocsPageURL.sameDocument(a, try XCTUnwrap(DocsPageURL.url(projectID: UUID(), path: "project-docs/knowledge/glossary.md"))))
    }

    func testTargets() {
        func target(_ path: String, folder: String = "project-docs") -> DocsLink.Target {
            DocsLink(projectID: id, path: path).target(folder: folder)
        }
        XCTAssertEqual(target("project-docs/features/analytics-v3/design/01-overview.html"), .feature(id: "analytics-v3", file: "design/01-overview.html"))
        XCTAssertEqual(target("project-docs/features/analytics-v3"), .feature(id: "analytics-v3", file: ""))
        XCTAssertEqual(target("project-docs/features/audit/verified/v5.md"), .feature(id: "audit", file: "verified/v5.md"))
        XCTAssertEqual(target("project-docs/knowledge/glossary.md"), .knowledge(slug: "glossary"))
        XCTAssertEqual(target("project-docs/knowledge/INDEX.md"), .knowledge(slug: nil))
        XCTAssertEqual(target("project-docs/knowledge"), .knowledge(slug: nil))
        XCTAssertEqual(target("project-docs/issues/tasks-archive.md"), .issues(file: "tasks-archive.md"))
        XCTAssertEqual(target("project-docs/project.md"), .other)
        XCTAssertEqual(target("shared/design/tokens.css"), .other)
        XCTAssertEqual(target("docs/knowledge/glossary.md"), .other, "another folder is not the docs")
        XCTAssertEqual(target("team/docs/knowledge/glossary.md", folder: "team/docs"), .knowledge(slug: "glossary"))
    }

    @MainActor
    func testNavigationFollowsALink() {
        let navigation = ProjectDocsNavigation()
        func open(_ path: String, anchor: String? = nil) -> ProjectDocsPage? {
            navigation.open(DocsLink(projectID: id, path: path, anchor: anchor), folder: "project-docs")
        }

        XCTAssertEqual(open("project-docs/knowledge/glossary.md", anchor: "site"), .knowledge)
        XCTAssertEqual(navigation.knowledgeSlug, "glossary")
        XCTAssertEqual(navigation.pendingAnchor, "site")
        XCTAssertEqual(navigation.takeAnchor(), "site")
        XCTAssertNil(navigation.takeAnchor())

        XCTAssertEqual(open("project-docs/features/seo/decisions.md", anchor: "d4"), .features)
        XCTAssertEqual(navigation.featureID, "seo")
        XCTAssertEqual(navigation.tab(of: "seo"), "decisions")
        XCTAssertEqual(navigation.pendingAnchor, "d4")

        XCTAssertEqual(open("project-docs/features/seo/design/02-list.html"), .features)
        XCTAssertEqual(navigation.tab(of: "seo"), "design")
        XCTAssertEqual(navigation.designScreens["seo"], "design/02-list.html")
        XCTAssertNil(navigation.pendingAnchor)

        XCTAssertEqual(open("project-docs/features/seo/verified/v5.md"), .features)
        XCTAssertEqual(navigation.featureFiles["seo"], "verified/v5.md")
        XCTAssertEqual(navigation.tab(of: "seo"), "design", "a loose file leaves the picked tab")
        navigation.pick(tab: "tasks", of: "seo")
        XCTAssertNil(navigation.featureFiles["seo"], "picking a tab closes the loose file")

        XCTAssertEqual(open("project-docs/features/seo/contract.md"), .features)
        XCTAssertEqual(navigation.tab(of: "seo"), "contract")

        XCTAssertEqual(open("project-docs/issues/tasks-archive.md"), .issues)
        XCTAssertTrue(navigation.showsIssueArchive)
        XCTAssertEqual(open("project-docs/issues/resolved-issues.md", anchor: "cms-12"), .issues)
        XCTAssertEqual(navigation.issueID, "cms-12")
        XCTAssertFalse(navigation.showsIssueArchive)

        XCTAssertNil(open("src/main.swift"))
        XCTAssertEqual(navigation.featureID, "seo", "a link out of the docs changes nothing")
    }

    func testTabsOfFiles() {
        XCTAssertEqual(ProjectDocsNavigation.tab(forFile: "feature.md"), "info")
        XCTAssertEqual(ProjectDocsNavigation.tab(forFile: "how-it-works.html"), "how")
        XCTAssertEqual(ProjectDocsNavigation.tab(forFile: "resolved-issues.md"), "issues")
        XCTAssertEqual(ProjectDocsNavigation.tab(forFile: "design/01-a.html"), "design")
        XCTAssertNil(ProjectDocsNavigation.tab(forFile: "design/shared.css"))
        XCTAssertNil(ProjectDocsNavigation.tab(forFile: "shots/t1/a.png"))
        XCTAssertEqual(ProjectDocsNavigation.tab(forFile: "qa-report.md"), "qa-report")
    }
}
