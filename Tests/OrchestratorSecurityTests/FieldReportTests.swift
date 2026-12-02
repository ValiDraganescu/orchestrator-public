import XCTest
import OrchestratorCore
import OrchestratorShared
@testable import OrchestratorSecurity

/// `grok-answer-CVE-2026-109618.md` / `grok-result-CVE-2026-109618.ndjson`:
/// one real `ask_grok` run (effort low, 2026-10-22, $0.17, 41 s) over the
/// prompt builder's output for CVE-2026-109618 (PHP2Shell).
final class FieldReportTests: XCTestCase {
    let php = CVESummary(id: "CVE-2026-109618", assigner: "php", updatedAt: Date(timeIntervalSince1970: 1_792_600_000),
                         title: "RCE via OOM corruption", summary: "PHP uses longjmp() for out-of-memory errors…",
                         cvssScore: 9.2, severity: .critical, references: ["https://github.com/php/php-src/security/advisories/GHSA-w8hw-w9fx-j79w"])
    let phpAffected = [AffectedPackage(vendor: "PHP Group", product: "PHP", ranges: [
        VersionRangeSpec(events: [.introduced("8.2.0"), .fixed("8.2.35")]),
        VersionRangeSpec(events: [.introduced("8.3.0"), .fixed("8.3.36")]),
        VersionRangeSpec(events: [.introduced("8.4.0"), .fixed("8.4.27")]),
        VersionRangeSpec(events: [.introduced("8.5.0"), .fixed("8.5.12")]),
    ], fixedVersions: ["8.2.35", "8.3.36", "8.4.27", "8.5.12"], source: .cna)]

    func testPromptFollowsTheSpecTemplate() {
        let prompt = FieldReports.prompt(cve: php, affected: phpAffected, fixed: nil)
        XCTAssertTrue(prompt.hasPrefix("Search X (x.com) first, then the web, for what developers are saying about CVE-2026-109618 (RCE via OOM corruption; affected: PHP Group PHP 8.2.0 ≤ v < 8.2.35, 8.3.0 ≤ v < 8.3.36, 8.4.0 ≤ v < 8.4.27, 8.5.0 ≤ v < 8.5.12; fixed per record: 8.2.35, 8.3.36, 8.4.27, 8.5.12). Answer tersely: 1) one-line summary; 2) the fix"), prompt)
        XCTAssertTrue(prompt.contains("```json\n{\"summary\""))
        XCTAssertTrue(prompt.contains("\"confirmedBy\": \"maintainer|thirdParty|none\""))
        // A matcher-found fix wins over the record's list; nothing at all reads "none stated".
        XCTAssertTrue(FieldReports.prompt(cve: php, affected: phpAffected, fixed: "8.4.27").contains("fixed per record: 8.4.27)"))
        XCTAssertTrue(FieldReports.prompt(cve: php, affected: [], fixed: nil).contains("affected: not stated; fixed per record: none stated)"))
        let pkg = AffectedPackage(ecosystem: .npm, package: "undici", ranges: [VersionRangeSpec(events: [.introduced("0"), .lastAffected("6.21.0")])], source: .osv)
        XCTAssertTrue(FieldReports.prompt(cve: php, affected: [pkg], fixed: nil).contains("affected: undici (npm) ≤ 6.21.0;"))
    }

    func testParsesTheRealGrokAnswer() throws {
        let text = try MatchingFixtures.text("grok-answer-CVE-2026-109618.md")
        let s = try XCTUnwrap(FieldReports.parseStructured(text))
        XCTAssertTrue(s.summary.hasPrefix("PHP OOM longjmp"))
        XCTAssertEqual(s.fix.versions, ["8.2.35", "8.3.36", "8.4.27", "8.5.12"])
        XCTAssertEqual(s.fix.confirmedBy, .maintainer)
        XCTAssertEqual(s.fix.links.first, "https://github.com/php/php-src/security/advisories/GHSA-w8hw-w9fx-j79w")
        XCTAssertEqual(s.mitigations.count, 4)
        XCTAssertTrue(s.exploitation.poc)
        XCTAssertEqual(s.exploitation.inTheWild, .reported)
        XCTAssertEqual(s.disputes.count, 3)
        XCTAssertTrue(s.disputes[0].claim.hasPrefix("CNA lists only PHP 8.2–8.5"))
        XCTAssertEqual(s.disputes[0].source, "https://cloud.google.com/blog/products/identity-security/responding-to-core-php-vulnerabilities-cve-2026-109618-cve-2026-109619")
        XCTAssertEqual(s.xPosts.count, 6)
        XCTAssertEqual(s.xPosts.first, "https://x.com/autumn_good_35/status/2112904192532910416")
    }

    func testBuildsAReportFromTheRealResultEvent() throws {
        let ndjson = try MatchingFixtures.text("grok-result-CVE-2026-109618.ndjson")
        let grok = try XCTUnwrap(AskGrokAnswer.parse(ndjson: ndjson))
        let answer = FieldReportAnswer(grok, runFolder: "/runs/x")
        let report = FieldReports.report(cveID: php.id, answer: answer, recordUpdatedAt: php.updatedAt, now: Date(timeIntervalSince1970: 1_792_650_000))
        XCTAssertEqual(report.cveID, "CVE-2026-109618")
        XCTAssertEqual(report.effort, "low")
        XCTAssertEqual(report.costUSD.map { ($0 * 1000).rounded() / 1000 }, 0.172)
        XCTAssertEqual(report.durationMS, 40582)
        XCTAssertEqual(report.grokSessionID, "01a1606e-d597-7ed1-808e-b072ca9408b0")
        XCTAssertEqual(report.xPostCount, 6)
        XCTAssertEqual(report.runFolder, "/runs/x")
        XCTAssertEqual(report.recordUpdatedAt, php.updatedAt)
        XCTAssertNotNil(report.structured)
        XCTAssertEqual(report.text, grok.text)
    }

    func testAnswerFromCommandResult() throws {
        let result = AnyCodable(["answer": "hello https://x.com/a/status/1 and https://x.com/a/status/1", "grok_session_id": "s",
                                 "cost_usd": 0.5, "duration_seconds": 12.5, "run_dir": "/r"] as [String: Any])
        let a = try XCTUnwrap(FieldReportAnswer(commandResult: result))
        XCTAssertEqual(a.sessionID, "s")
        XCTAssertEqual(a.costUSD, 0.5)
        XCTAssertEqual(a.durationMS, 12500)
        XCTAssertEqual(a.runFolder, "/r")
        XCTAssertEqual(a.xPostLinks, ["https://x.com/a/status/1"])
        XCTAssertNil(FieldReportAnswer(commandResult: AnyCodable(["nope": 1])))
    }

    func testParserTakesTheLastBlockAndToleratesMissingKeys() throws {
        let text = """
        Some prose with an early block:
        ```json
        {"summary": "first"}
        ```
        and the real one:
        ```json
        {"fix": {"versions": "1.2.3", "confirmedBy": "third_party"}, "exploitation": {"poc": "yes"}, "disputes": ["range wrong"], "x_posts": ["https://x.com/u/status/9"]}
        ```
        """
        let s = try XCTUnwrap(FieldReports.parseStructured(text))
        XCTAssertEqual(s.summary, "")
        XCTAssertEqual(s.fix.versions, ["1.2.3"])
        XCTAssertEqual(s.fix.confirmedBy, .thirdParty)
        XCTAssertTrue(s.exploitation.poc)
        XCTAssertEqual(s.exploitation.inTheWild, .unknown)
        XCTAssertEqual(s.disputes, [FieldReport.Dispute(claim: "range wrong")])
        XCTAssertEqual(s.xPosts, ["https://x.com/u/status/9"])
        XCTAssertEqual(s.mitigations, [])
    }

    func testParserIgnoresNonHTTPLinksAndUnfencedJSON() throws {
        let fenced = "```json\n{\"fix\": {\"links\": [\"javascript:alert(1)\", \"https://ok\"]}}\n```"
        XCTAssertEqual(try XCTUnwrap(FieldReports.parseStructured(fenced)).fix.links, ["https://ok"])
        XCTAssertNil(FieldReports.parseStructured("{\"summary\": \"not fenced\"}"))
    }

    func testMalformedAnswersGiveNilStructured() {
        XCTAssertNil(FieldReports.parseStructured("No JSON here at all."))
        XCTAssertNil(FieldReports.parseStructured("```json\n{\"summary\": \"unterminated\n```"))
        XCTAssertNil(FieldReports.parseStructured("```json\n[1, 2, 3]\n```"), "an array is not a report")
        XCTAssertNil(FieldReports.parseStructured("```json\n```"))
        let report = FieldReports.report(cveID: "CVE-1", answer: FieldReportAnswer(text: "nothing"), recordUpdatedAt: nil)
        XCTAssertNil(report.structured)
        XCTAssertEqual(report.text, "nothing")
        XCTAssertEqual(report.xPostCount, 0)
    }

    // MARK: Policy

    func finding(_ cve: String, scope: InventoryScope? = nil, fixed: String? = nil, possible: Bool = false, status: FindingStatus = .open) -> Finding {
        Finding(scope: scope ?? .checkout(projectID: UUID(), checkoutPath: "/r"), vulnID: cve, cveID: cve, ecosystem: .npm, package: "p",
                installed: "1", source: "l", fixed: fixed, fixSource: fixed == nil ? .none : .osv, possible: possible, status: status)
    }

    func testAutoEligibility() {
        let kev = CVESummary(id: "CVE-K", severity: .low, kevAddedAt: Date())
        let critical = CVESummary(id: "CVE-C", severity: .critical)
        let medium = CVESummary(id: "CVE-M", severity: .medium)
        XCTAssertTrue(FieldReports.isAutoEligible(cve: kev, findings: [finding("CVE-K", fixed: "2")]))
        XCTAssertTrue(FieldReports.isAutoEligible(cve: critical, findings: [finding("CVE-C", fixed: "2")]))
        XCTAssertFalse(FieldReports.isAutoEligible(cve: medium, findings: [finding("CVE-M", fixed: "2")]))
        XCTAssertTrue(FieldReports.isAutoEligible(cve: medium, findings: [finding("CVE-M")]), "no fix → eligible")
        XCTAssertFalse(FieldReports.isAutoEligible(cve: kev, findings: []), "no finding anywhere")
        XCTAssertFalse(FieldReports.isAutoEligible(cve: kev, findings: [finding("CVE-X")]), "finding for another CVE")
        XCTAssertFalse(FieldReports.isAutoEligible(cve: kev, findings: [finding("CVE-K", scope: .thisMac)]), "This Mac is not a project")
        XCTAssertFalse(FieldReports.isAutoEligible(cve: kev, findings: [finding("CVE-K", possible: true)]), "name-only matches don't page Grok")
        XCTAssertFalse(FieldReports.isAutoEligible(cve: kev, findings: [finding("CVE-K", status: .ignored)]))
        XCTAssertFalse(FieldReports.isAutoEligible(cve: kev, findings: [finding("CVE-K", status: .fixed)]))
    }

    func testRefreshRules() {
        let t0 = Date(timeIntervalSince1970: 1_792_000_000)
        let day: TimeInterval = 24 * 3600
        var cve = CVESummary(id: "CVE-1", updatedAt: t0, seenAt: t0)
        let report = FieldReport(cveID: "CVE-1", createdAt: t0, text: "", recordUpdatedAt: t0)
        XCTAssertFalse(FieldReports.isRefreshDue(report: report, cve: cve, hasOpenFinding: true, now: t0 + 3600), "fresh")
        cve.updatedAt = t0 + 600
        XCTAssertTrue(FieldReports.isRefreshDue(report: report, cve: cve, hasOpenFinding: false, now: t0 + 3600), "record moved")
        cve.updatedAt = t0
        cve.kevAddedAt = t0 + 100
        XCTAssertTrue(FieldReports.isRefreshDue(report: report, cve: cve, hasOpenFinding: false, now: t0 + 3600), "KEV added")
        cve.kevAddedAt = nil
        XCTAssertTrue(FieldReports.isRefreshDue(report: report, cve: cve, hasOpenFinding: true, now: t0 + day + 1), "daily while open")
        XCTAssertFalse(FieldReports.isRefreshDue(report: report, cve: cve, hasOpenFinding: false, now: t0 + day + 1), "nothing open")
        XCTAssertFalse(FieldReports.isRefreshDue(report: report, cve: cve, hasOpenFinding: true, now: t0 + 8 * day), "past the 7-day window")
        let later = FieldReport(cveID: "CVE-1", createdAt: t0 + 5 * day, text: "", recordUpdatedAt: t0)
        XCTAssertTrue(FieldReports.isRefreshDue(report: later, cve: cve, hasOpenFinding: true, now: t0 + 6 * day + 1))
        XCTAssertFalse(FieldReports.isRefreshDue(report: later, cve: cve, hasOpenFinding: true, now: t0 + 5 * day + 3600))
    }

    func testBudgetLedger() {
        let now = Date()
        let reports = [FieldReport(cveID: "a", createdAt: now, costUSD: 0.2, text: ""),
                       FieldReport(cveID: "b", createdAt: now.addingTimeInterval(-60), costUSD: 0.3, text: ""),
                       FieldReport(cveID: "c", createdAt: now.addingTimeInterval(-3 * 24 * 3600), costUSD: 4, text: ""),
                       FieldReport(cveID: "d", createdAt: now, costUSD: nil, text: "")]
        XCTAssertEqual(FieldReports.spentToday(reports: reports, now: now), 0.5, accuracy: 0.0001)
        XCTAssertTrue(FieldReports.Budget(dailyUSD: 5, spentTodayUSD: 0.5).allowsRun)
        XCTAssertFalse(FieldReports.Budget(dailyUSD: 5, spentTodayUSD: 4.8).allowsRun, "0.25 estimate would cross")
        XCTAssertTrue(FieldReports.Budget(dailyUSD: 5, spentTodayUSD: 4.75).allowsRun)
        XCTAssertEqual(FieldReports.Budget(dailyUSD: 5, spentTodayUSD: 7).remainingUSD, 0)
        XCTAssertEqual(FieldReports.Budget(spentTodayUSD: 1).dailyUSD, FieldReports.defaultDailyBudgetUSD)
    }

    // MARK: Runner

    func testRunnerCapsConcurrencyAndJoinsInFlightCVEs() async throws {
        let text = try MatchingFixtures.text("grok-answer-CVE-2026-109618.md")
        let engine = FakeFieldReportEngine(answer: FieldReportAnswer(text: text, sessionID: "s", costUSD: 0.1, durationMS: 10))
        engine.delayNS = 50_000_000
        let runner = FieldReportRunner(engine: engine, maxConcurrent: 2)
        let cves = (0..<5).map { CVESummary(id: "CVE-\($0)", updatedAt: Date(timeIntervalSince1970: 1)) }
        let reports = try await withThrowingTaskGroup(of: FieldReport.self) { group in
            for cve in cves + [cves[0]] {   // CVE-0 asked twice at once
                group.addTask { try await runner.run(FieldReportRunner.Request(cve: cve, affected: [], fixed: nil)) }
            }
            var out: [FieldReport] = []
            for try await r in group { out.append(r) }
            return out
        }
        XCTAssertEqual(reports.count, 6)
        XCTAssertEqual(engine.questions.count, 5, "the duplicate joined the in-flight run")
        XCTAssertLessThanOrEqual(engine.peak, 2)
        XCTAssertGreaterThanOrEqual(engine.peak, 1)
        XCTAssertEqual(reports.first?.structured?.fix.confirmedBy, .maintainer)
        XCTAssertEqual(reports.first?.recordUpdatedAt, Date(timeIntervalSince1970: 1))
        let active = await runner.activeCount
        XCTAssertEqual(active, 0)
    }
}
