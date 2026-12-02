import XCTest
@testable import OrchestratorProjectDocs

final class IssueTrackerTests: XCTestCase {
    private let tracker = """
    # Tasks

    **Done 1 / 3** · To do 2

    | State | Task | Worker | Needs | Done when | Tags |
    |---|---|---|---|---|---|
    | To do | **list-leak** · A List leaks every column (Major, CMS, public page rendering (Lists)) | — | audit T18 | No \\| column leaks. | `severity:major` `effort:medium` `system:cms` `topic:security` |
    | To do | **gate-typo** · A typo passes the gate (Minor, tooling) | — | audit T16 | A typo fails. | `severity:minor` `effort:easy` `SYSTEM:tooling` `needs-clarification` |
    | To do | not a row without an id | | | | |

    """
    private let archive = "| State | Task | Worker | Needs | Done when |\n|---|---|---|---|---|\n| Done | **old** · Fixed (Note, docs) | PR #1 | x | y |\n"

    private func row(_ id: String, _ tags: [String], title: String = "", area: String = "") -> IssueRow {
        IssueRow(id: id, title: title, severity: "", area: area, state: "", worker: "", needs: "", doneWhen: "", tags: tags)
    }

    func testRowsSeverityWithBracketsInTheAreaEscapedPipesAndTags() {
        let rows = IssueTracker.parseTable(tracker)
        XCTAssertEqual(rows.map { [$0.id, $0.title, $0.severity, $0.area, $0.doneWhen] }, [
            ["list-leak", "A List leaks every column", "Major", "CMS, public page rendering (Lists)", "No | column leaks."],
            ["gate-typo", "A typo passes the gate", "Minor", "tooling", "A typo fails."],
        ])
        XCTAssertEqual(rows.map(\.tags), [["severity:major", "effort:medium", "system:cms", "topic:security"], ["severity:minor", "effort:easy", "system:tooling", "needs-clarification"]])
        XCTAssertEqual(rows.map { [$0.state, $0.worker, $0.needs] }, [["To do", "—", "audit T18"], ["To do", "—", "audit T16"]])
    }

    func testATableWithoutATagsColumnGivesRowsWithNoTags() {
        let rows = IssueTracker.parseTable(archive)
        XCTAssertEqual(rows.map { [$0.id, $0.severity, $0.worker] }, [["old", "Note", "PR #1"]])
        XCTAssertEqual(rows[0].tags, [])
    }

    func testOnlyTheFirstTableWithATaskColumnCountsAndARowWithoutSeverityKeepsItsTitle() {
        let rows = IssueTracker.parseTable("| A | B |\n|---|---|\n| **x** | y |\n\n| Task | State |\r\n|:--|--:|\r\n| **plain** · Just a title (not a severity) | Done |\r\n\n| Task |\n|---|\n| **later** · ignored |\n")
        XCTAssertEqual(rows.map { [$0.id, $0.title, $0.severity, $0.area, $0.state] }, [["plain", "Just a title (not a severity)", "", "", "Done"]])
        XCTAssertEqual(IssueTracker.parseTable(""), [])
    }

    func testTagsParseFromBackticksLowercasedWithoutRepeatsAFilterFromOneValue() {
        XCTAssertEqual(IssueTags.parse(cell: "`Severity:Major` text `effort:easy` `severity:major`"), ["severity:major", "effort:easy"])
        XCTAssertEqual(IssueTags.parseFilter(" severity:major,,TOPIC:security,severity:major "), ["severity:major", "topic:security"])
        XCTAssertEqual([IssueTags.group(of: "severity:major"), IssueTags.group(of: "needs-clarification")], ["severity", "flag"])
    }

    func testORWithinAGroupANDAcrossGroupsAnEmptyFilterPassesAll() {
        let row = ["severity:minor", "effort:easy", "system:cms", "system:manager", "needs-clarification"]
        XCTAssertTrue(IssueTags.matches(tags: row, filter: []))
        XCTAssertFalse(IssueTags.matches(tags: row, filter: ["severity:major"]))
        XCTAssertTrue(IssueTags.matches(tags: row, filter: ["severity:major", "severity:minor"]))
        XCTAssertFalse(IssueTags.matches(tags: row, filter: ["severity:minor", "system:router"]))
        XCTAssertTrue(IssueTags.matches(tags: row, filter: ["severity:minor", "system:router", "system:manager"]))
        XCTAssertTrue(IssueTags.matches(tags: row, filter: ["needs-clarification", "effort:easy"]))
        XCTAssertFalse(IssueTags.matches(tags: ["severity:minor"], filter: ["needs-clarification"]))
    }

    func testTagGroupsInTheirOrderValuesByCountFlagsAsTheirOwnGroup() {
        let groups = IssueTags.groups(in: [
            row("a", ["severity:minor", "system:cms", "zeta:x"]),
            row("b", ["severity:minor", "severity:major", "needs-clarification", "effort:easy"]),
        ])
        XCTAssertEqual(groups.map(\.group), ["severity", "effort", "flag", "system", "zeta"])
        XCTAssertEqual(groups.map { $0.tags.map { "\($0.value)=\($0.count)" } }, [["minor=2", "major=1"], ["easy=1"], ["needs-clarification=1"], ["cms=1"], ["x=1"]])
        XCTAssertEqual(groups[2].tags[0].tag, "needs-clarification")
        XCTAssertEqual(groups[0].tags[0].tag, "severity:minor")
    }

    func testTheTrackerReadFromItsFolderCountsBySeverityFilterAndQuery() {
        let fixture = DocsFixture(self)
        fixture.put("issues/tasks.md", tracker)
        fixture.put("issues/tasks-archive.md", archive)
        let issues = IssueTracker(docs: fixture.docs)
        let snapshot = issues.read()
        XCTAssertEqual([snapshot.open.count, snapshot.archive.count], [2, 1])
        XCTAssertEqual(IssueTracker.severities.map(snapshot.openCount), [1, 1, 0, 0])
        XCTAssertEqual(issues.rows().map(\.id), ["list-leak", "gate-typo"])
        XCTAssertEqual(issues.rows(archive: true).map(\.id), ["old"])
        XCTAssertEqual(issues.rows(tags: ["severity:major", "severity:minor", "system:cms"]).map(\.id), ["list-leak"])
        XCTAssertEqual(issues.rows(tags: [" Needs-Clarification "]).map(\.id), ["gate-typo"])
        XCTAssertEqual(issues.rows(query: "LEAKS  lists").map(\.id), ["list-leak"])
        XCTAssertEqual(issues.rows(query: "gate-typo").map(\.id), ["gate-typo"])
        XCTAssertEqual(issues.rows(query: "tooling").map(\.id), ["gate-typo"])
        XCTAssertEqual(issues.rows(query: "audit").map(\.id), [], "Needs is not searched")
        XCTAssertEqual(issues.rows(tags: ["severity:major"], query: "typo").map(\.id), [])
        XCTAssertEqual(issues.tagGroups().first?.tags.map(\.tag), ["severity:major", "severity:minor"])
        XCTAssertEqual(issues.tagGroups(archive: true), [])
    }

    func testAMissingTrackerIsEmpty() {
        let issues = IssueTracker(docs: DocsFixture(self).docs)
        XCTAssertEqual(issues.read(), IssueSnapshot(open: [], archive: []))
        XCTAssertEqual(issues.threads(), [])
        XCTAssertNil(issues.thread(id: "x"))
    }

    // MARK: Threads

    private let threads = """
    # Resolved issues

    One thread per issue, open threads first.

    <!-- Copy this block for each issue.

    ## <id>: <title>

    **Task** T3 · **Status** Open
    -->

    ## list-leak: A List leaks `every` column

    **Task** list-leak · **Status** In review

    **Supervisor** (supervisor) · 2026-11-12 00:40 · Note (was Minor) · shared · from audit T18

    What it is, and where.

    **Suggested fix**: escape the column.

    ```
    ## not a heading
    ```

    **t18-collection-sql** (worker) · 2026-11-12 00:44

    Fixed in `abc123`.

    **Supervisor** · 2026-11-12

    Merged.

    ## D4: Keep the cap

    **Task** Design · **Status** Resolved

    Ruled before any message.

    ## Loose heading

    Free text.

    """

    func testThreadsSplitOnHeadingsOutsideCodeAndComments() {
        let all = IssueThread.parse(threads)
        XCTAssertEqual(all.map(\.id), ["list-leak", "d4", "loose-heading"])
        XCTAssertEqual(all.map(\.title), ["A List leaks every column", "Keep the cap", "Loose heading"])
        XCTAssertEqual(all.map(\.task), ["list-leak", "Design", ""])
        XCTAssertEqual(all.map(\.status), ["In review", "Resolved", ""])
        XCTAssertEqual(all.map(\.isResolved), [false, true, false])
        XCTAssertEqual(all.map(\.preamble), ["", "Ruled before any message.", "Free text."])
        XCTAssertEqual(all.map(\.messages.count), [3, 0, 0])
    }

    func testAThreadsMessagesAndItsMarkdown() throws {
        let thread = try XCTUnwrap(IssueThread.find(id: "LIST-LEAK", in: threads))
        XCTAssertEqual(thread.messages.map(\.author), ["Supervisor", "t18-collection-sql", "Supervisor"])
        XCTAssertEqual(thread.messages.map(\.role), ["supervisor", "worker", ""])
        XCTAssertEqual(thread.messages.map(\.date), ["2026-11-12 00:40", "2026-11-12 00:44", "2026-11-12"])
        XCTAssertEqual(thread.messages.map(\.tag), ["Note (was Minor) · shared · from audit T18", "", ""])
        XCTAssertEqual(thread.messages[0].body, "What it is, and where.\n\n**Suggested fix**: escape the column.\n\n```\n## not a heading\n```")
        XCTAssertEqual(thread.messages[2].body, "Merged.")
        XCTAssertTrue(thread.markdown.hasPrefix("## list-leak: A List leaks `every` column\n\n**Task** list-leak · **Status** In review\n"))
        XCTAssertTrue(thread.markdown.hasSuffix("\n\nMerged."))
        XCTAssertNil(IssueThread.find(id: "nope", in: threads))
    }

    func testThreadsOfTheTrackerAndOfAFeature() throws {
        let fixture = DocsFixture(self)
        fixture.put("issues/resolved-issues.md", threads)
        fixture.put("features/demo/resolved-issues.md", "# Resolved issues\n\n## csv-timeout: The export times out\n\n**Task** T3 · **Status** Open\n\n**Vali** (user) · 2026-11-01 10:00 · Overruled by you\n\nNo.\n")
        XCTAssertEqual(IssueTracker(docs: fixture.docs).thread(id: "d4")?.status, "Resolved")
        XCTAssertEqual(IssueTracker(docs: fixture.docs).threads().count, 3)
        let feature = try FeatureCatalog(docs: fixture.docs).threads(of: "demo")
        XCTAssertEqual(feature.map(\.id), ["csv-timeout"])
        XCTAssertEqual(feature[0].messages.map { [$0.author, $0.role, $0.tag, $0.body] }, [["Vali", "user", "Overruled by you", "No."]])
        XCTAssertThrowsError(try FeatureCatalog(docs: fixture.docs).threads(of: "nope"))
    }
}
