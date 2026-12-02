import XCTest
@testable import OrchestratorDatabases

final class FindingsLedgerTests: XCTestCase {
    typealias F = Fixture

    func testFirstCaptureMarksNothingNew() {
        let capture = UUID()
        let out = FindingsLedger.merge(produced: [F.finding("a", captureID: capture)], existing: [], connectionID: F.connectionID,
                                       scope: .capture(id: capture, final: true, hasPrevious: false))
        XCTAssertEqual(out.map(\.isNew), [false])
    }

    func testNewAndGoneAgainstThePreviousCapture() {
        let previous = UUID()
        let capture = UUID()
        let existing = [
            F.finding("kept", captureID: previous),
            F.finding("disappears", captureID: previous),
            F.finding("aside", captureID: previous, status: .setAside),
            F.finding("back", captureID: previous, status: .gone),
        ]
        let produced = [F.finding("kept", captureID: capture, firstSeen: F.t0.addingTimeInterval(999)),
                        F.finding("fresh", captureID: capture), F.finding("aside", captureID: capture), F.finding("back", captureID: capture)]
        let out = FindingsLedger.merge(produced: produced, existing: existing, connectionID: F.connectionID,
                                       scope: .capture(id: capture, final: true, hasPrevious: true))
        let byID = Dictionary(out.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byID["kept"]?.isNew, false)
        XCTAssertEqual(byID["kept"]?.firstSeen, F.t0, "first seen survives")
        XCTAssertEqual(byID["fresh"]?.isNew, true)
        XCTAssertEqual(byID["back"]?.isNew, true)
        XCTAssertEqual(byID["back"]?.status, .open)
        XCTAssertEqual(byID["disappears"]?.status, .gone)
        XCTAssertEqual(byID["aside"]?.status, .setAside, "set-aside ones stay aside")
        XCTAssertEqual(byID["aside"]?.isNew, false)
    }

    func testPartialAnalysisNeverMarksGoneAndKeepsNewWithinTheCapture() {
        let previous = UUID()
        let capture = UUID()
        let existing = [F.finding("old", captureID: previous), F.finding("fresh", captureID: capture, isNew: true)]
        let out = FindingsLedger.merge(produced: [F.finding("fresh", captureID: capture)], existing: existing, connectionID: F.connectionID,
                                       scope: .capture(id: capture, final: false, hasPrevious: true))
        XCTAssertEqual(out.map(\.id), ["fresh"])
        XCTAssertEqual(out.first?.isNew, true)
    }

    func testStructuralRunOnlyMarksStructuralFindingsGone() {
        let existing = [F.finding("queries/hot/1", captureID: UUID()), F.finding("bloat/public.t"), F.finding("indexes/duplicate/public.i")]
        let out = FindingsLedger.merge(produced: [F.finding("indexes/duplicate/public.i")], existing: existing, connectionID: F.connectionID,
                                       scope: .structural)
        let byID = Dictionary(out.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byID["bloat/public.t"]?.status, .gone)
        XCTAssertNil(byID["queries/hot/1"])
        XCTAssertEqual(byID["indexes/duplicate/public.i"]?.isNew, false)
    }

    func testSeenOnJoinsTheProjectsConnections() {
        let local = UUID()
        let existing = [F.finding("indexes/unused/public.i", connection: local, seenOn: ["local"])]
        let out = FindingsLedger.merge(produced: [F.finding("indexes/unused/public.i")], existing: existing, connectionID: F.connectionID,
                                       scope: .structural)
        let mine = out.first { $0.connectionID == F.connectionID }
        let theirs = out.first { $0.connectionID == local }
        XCTAssertEqual(mine?.seenOn, ["prod primary", "local"])
        XCTAssertEqual(theirs?.seenOn, ["local", "prod primary"])
    }
}

final class FindingFormatterTests: XCTestCase {
    private let finding = DatabaseFinding(
        id: "indexes/missing-fk/public.payments(invoice_id)", projectID: Fixture.projectID, connectionID: Fixture.connectionID,
        captureID: nil, severity: .low, category: .indexes, title: "Foreign key payments.invoice_id has no index",
        summary: "deleting a row of invoices scans payments",
        stats: [.init("payments rows", "290k"), .init("Index", "none")],
        evidence: "No index on payments starts with invoice_id.", direction: "An index led by invoice_id is the usual answer.",
        checkSQL: "SELECT conname FROM pg_constraint;", seenOn: ["prod primary", "local"])

    private let markdown = """
        ### [Low] Foreign key payments.invoice_id has no index

        **Database:** billing (prod primary, local)\u{20}\u{20}
        **Finding id:** `indexes/missing-fk/public.payments(invoice_id)`

        - payments rows: 290k
        - Index: none

        **What we saw.** No index on payments starts with invoice_id.

        **Where to look.** An index led by invoice_id is the usual answer.

        ```sql
        SELECT conname FROM pg_constraint;
        ```
        """

    func testMarkdown() {
        XCTAssertEqual(DatabaseExplorerStore.format(finding, as: .markdown, connectionName: "billing"), markdown)
    }

    func testIssue() {
        let body = markdown.components(separatedBy: "\n").dropFirst(2).joined(separator: "\n")
        XCTAssertEqual(DatabaseExplorerStore.format(finding, as: .issue, connectionName: "billing"),
                       "Title: [db] Foreign key payments.invoice_id has no index\n\n\(body)\n\n"
                       + "Found by Orchestrator · Databases › Findings. Re-run the SQL above to confirm before fixing.")
    }

    func testOneLine() {
        XCTAssertEqual(DatabaseExplorerStore.format(finding, as: .oneLine, connectionName: "billing"),
                       "Low: Foreign key payments.invoice_id has no index (deleting a row of invoices scans payments). "
                       + "No index on payments starts with invoice_id. An index led by invoice_id is the usual answer.")
    }

    func testFormatAllSortsBySeverity() {
        var high = finding
        high.id = "bloat/public.t"
        high.severity = .high
        high.title = "t is 60% dead rows"
        let lines = DatabaseExplorerStore.formatAll([finding, high], as: .oneLine, connectionName: "billing").components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].hasPrefix("High: t is 60% dead rows"))
        let prompt = DatabaseExplorerStore.formatAll([finding, high], as: .agentPrompt, connectionName: "billing")
        XCTAssertEqual(prompt.components(separatedBy: "\n\n---\n\n").count, 2)
    }

    func testNumbers() {
        XCTAssertEqual(FindingText.count(3_410), "3,410")
        XCTAssertEqual(FindingText.count(41_800_000), "41,800,000")
        XCTAssertEqual(FindingText.compact(458_000), "458k")
        XCTAssertEqual(FindingText.compact(1_210_000), "1.2M")
        XCTAssertEqual(FindingText.compact(9_999), "9,999")
        XCTAssertEqual(FindingText.milliseconds(1_184.2), "1,184 ms")
        XCTAssertEqual(FindingText.duration(ms: 1_184), "1.2 s")
        XCTAssertEqual(FindingText.bytes(61 * 1_048_576), "61 MB")
        XCTAssertEqual(FindingText.percent(0.384), "38%")
        XCTAssertEqual(FindingText.age(9 * 86_400), "9 days")
        XCTAssertEqual(FindingText.window(24 * 3_600), "24 h")
    }
}
