import XCTest
@testable import OrchestratorProjectDocs

final class FeatureCatalogTests: XCTestCase {
    func testListReadsTitleStartedAndStatus() {
        let fixture = DocsFixture(self)
        fixture.put("features/demo/feature.md", "# Demo\n\n- **Started**: 2026-11-10 09:00\n- **Status**: Design\n")
        let list = FeatureCatalog(docs: fixture.docs).list()
        XCTAssertEqual(list.map { [$0.id, $0.title, $0.started, $0.status, String($0.isDone)] }, [["demo", "Demo", "2026-11-10 09:00", "Design", "false"]])
        XCTAssertEqual(list[0].folder.path, fixture.docs.appendingPathComponent("features/demo").path)
    }

    func testNewestFirstUndatedLastAndDoneByStatus() {
        let fixture = DocsFixture(self)
        fixture.put("features/old/feature.md", "# Old\n\n- **Started**: 2026-10-01\n- **Status**: Done (merged in PR #4)\n")
        fixture.put("features/new/feature.md", "# New\n\n- **Started**: 2026-11-10 09:00\n- **Status**: done\n")
        fixture.put("features/mid/feature.md", "# Mid\n\n- **Started**: 2026-11-01 10:00\n- **Status**: Doneish\n")
        fixture.put("features/zeta/feature.md", "No heading here\n")
        fixture.put("features/alpha/tasks.md", "# Tasks\n")
        fixture.put("features/.hidden/feature.md", "# Hidden\n")
        fixture.put("features/loose.md", "# A file, not a feature\n")
        let list = FeatureCatalog(docs: fixture.docs).list()
        XCTAssertEqual(list.map(\.id), ["new", "mid", "old", "alpha", "zeta"])
        XCTAssertEqual(list.map(\.isDone), [true, false, true, false, false])
        XCTAssertEqual(list.map(\.title), ["New", "Mid", "Old", "alpha", "zeta"])
    }

    func testAMissingFeaturesFolderIsEmpty() {
        XCTAssertEqual(FeatureCatalog(docs: DocsFixture(self).docs).list(), [])
    }

    func testFeatureIDsAreKebabCaseAndNeverAPath() {
        for id in ["demo", "a1-b2", "9lives"] { XCTAssertTrue(FeatureCatalog.isValidID(id), id) }
        for id in ["", "-demo", "Demo", "a b", "a/b", "../x", "a.b", "a_b", "demo\n"] { XCTAssertFalse(FeatureCatalog.isValidID(id), id) }
        let catalog = FeatureCatalog(docs: DocsFixture(self).docs)
        XCTAssertThrowsError(try catalog.folder(of: "../x")) { XCTAssertEqual($0 as? DocsModelError, .invalidFeatureID("../x")) }
        XCTAssertThrowsError(try catalog.tabs(of: "nope")) { XCTAssertEqual($0 as? DocsModelError, .noFeature("nope")) }
        XCTAssertNil(catalog.feature("nope"))
    }

    func testTabsInTheFixedOrderThenEveryOtherMarkdownFile() throws {
        let fixture = DocsFixture(self)
        for file in ["feature.md", "decisions.md", "tasks.md", "spike.md", "qa-report.md", "contract.md", "comments.json", "notes.txt",
                     "design/02-cms-goals.html", "design/01-cms-analytics_overview.html", "design/shared.js", "shots/a.md", ".hidden.md"] {
            fixture.put("features/demo/\(file)", "x")
        }
        let tabs = try FeatureCatalog(docs: fixture.docs).tabs(of: "demo")
        XCTAssertEqual(tabs.map(\.id), ["info", "design", "how", "decisions", "security", "tasks", "issues", "contract", "qa-report", "spike"])
        XCTAssertEqual(tabs.suffix(3).map(\.label), ["Contract", "Qa report", "Spike"])
        XCTAssertEqual(tabs.map { $0.file ?? "-" }, ["feature.md", "-", "how-it-works.html", "decisions.md", "security.md", "tasks.md", "resolved-issues.md", "contract.md", "qa-report.md", "spike.md"])
        XCTAssertEqual(tabs.map(\.isMissing), [false, false, true, false, true, false, true, false, false, false])
        XCTAssertEqual(tabs.map(\.kind), [.info, .design, .how, .decisions, .security, .tasks, .issues, .extra, .extra, .extra])
        XCTAssertEqual(tabs[1].screens.map(\.file), ["design/01-cms-analytics_overview.html", "design/02-cms-goals.html"])
        XCTAssertEqual(tabs[1].screens.map(\.label), ["Cms analytics overview", "Cms goals"])
    }

    func testDesignTabIsMissingWithoutAScreen() throws {
        let fixture = DocsFixture(self)
        fixture.put("features/demo/design/shared.js", "x")
        let design = try FeatureCatalog(docs: fixture.docs).tabs(of: "demo")[1]
        XCTAssertTrue(design.isMissing)
        XCTAssertEqual(design.screens, [])
    }

    // MARK: create

    private func links(_ text: String) -> [String] {
        Rx(#"(?:href|src)="([^"]+\.(?:css|js))""#).all(text).compactMap { $0[1] }
    }

    func testCreateCopiesTheTemplateAndLinksTheAppAssets() throws {
        let fixture = DocsFixture(self)
        let catalog = FeatureCatalog(docs: fixture.docs)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 9, minute: 5, second: 40))!
        let result = try catalog.create(feature: "demo", title: "Demo", summary: "A demo.", now: now)
        XCTAssertEqual(result.kept, [])
        XCTAssertEqual(result.written, ["decisions.md", "design/01-screen.html", "feature.md", "how-it-works.html", "resolved-issues.md", "security.md", "shots/.gitkeep"])
        let feature = try XCTUnwrap(fixture.read("features/demo/feature.md"))
        XCTAssertTrue(feature.hasPrefix("# Demo\n\nA demo.\n"), feature)
        XCTAssertTrue(feature.contains("- **Branch**: `feat/demo`\n- **Started**: 2026-11-12 09:05\n- **Status**: Discovery"), feature)
        XCTAssertEqual(links(try XCTUnwrap(fixture.read("features/demo/how-it-works.html"))), ["../../app/tokens.css", "../../app/page.css", "../../app/diagram.js"])
        XCTAssertEqual(links(try XCTUnwrap(fixture.read("features/demo/design/01-screen.html"))), ["../../../app/tokens.css", "../../../app/page.css"])
        for file in result.written where file.hasSuffix(".md") || file.hasSuffix(".html") {
            XCTAssertFalse(try XCTUnwrap(fixture.read("features/demo/\(file)")).contains("__"), "\(file) still has a placeholder")
        }
        XCTAssertEqual(catalog.list().map { [$0.id, $0.title, $0.started, $0.status] }, [["demo", "Demo", "2026-11-12 09:05", "Discovery"]])
        // No contract and no task list: a new feature has no Tasks tab.
        XCTAssertEqual(try catalog.tabs(of: "demo").map(\.id), ["info", "design", "how", "decisions", "security", "issues"])
        XCTAssertEqual(try catalog.tabs(of: "demo").map(\.isMissing), Array(repeating: false, count: 6))
        // The template's example block sits in a comment: no thread yet.
        XCTAssertEqual(try catalog.threads(of: "demo"), [])
    }

    func testCreateDefaultsTheTitleToTheID() throws {
        let fixture = DocsFixture(self)
        try FeatureCatalog(docs: fixture.docs).create(feature: "mcp-preview")
        XCTAssertTrue(try XCTUnwrap(fixture.read("features/mcp-preview/feature.md")).hasPrefix("# Mcp preview\n"))
    }

    func testCreateNeverOverwritesAndFillsInAnOlderFolder() throws {
        let fixture = DocsFixture(self)
        let catalog = FeatureCatalog(docs: fixture.docs)
        fixture.put("features/demo/feature.md", "# Mine\n")
        fixture.put("features/demo/design/05-real.html", "<p>mine</p>")
        let first = try catalog.create(feature: "demo", title: "Demo")
        XCTAssertEqual(first.kept, ["design/01-screen.html", "feature.md"])
        XCTAssertEqual(first.written, ["decisions.md", "how-it-works.html", "resolved-issues.md", "security.md", "shots/.gitkeep"])
        XCTAssertEqual(fixture.read("features/demo/feature.md"), "# Mine\n")
        XCTAssertFalse(fixture.exists("features/demo/design/01-screen.html"))
        fixture.put("features/demo/decisions.md", "# My decisions\n")
        let second = try catalog.create(feature: "demo", title: "Other")
        XCTAssertEqual(second.written, [])
        XCTAssertEqual(second.kept.count, 7)
        XCTAssertEqual(fixture.read("features/demo/decisions.md"), "# My decisions\n")
    }

    func testCreateRefusesABadID() {
        let fixture = DocsFixture(self)
        XCTAssertThrowsError(try FeatureCatalog(docs: fixture.docs).create(feature: "../escape")) {
            XCTAssertEqual($0 as? DocsModelError, .invalidFeatureID("../escape"))
        }
        XCTAssertFalse(fixture.exists("features"))
    }
}
