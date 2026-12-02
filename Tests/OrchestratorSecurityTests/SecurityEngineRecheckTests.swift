import XCTest
@testable import OrchestratorSecurity

/// The one-off re-check of stored findings when `Matcher.revision` moves:
/// the CNA findings the old rules wrote, run through the current matcher.
final class SecurityEngineRecheckTests: XCTestCase {
    var h: EngineHarness!

    override func setUpWithError() throws {
        h = EngineHarness(db: try makeDatabase())
    }

    func testStoredCNAFindingsFollowTheCurrentMatcherOnce() async throws {
        let scope = InventoryScope.checkout(projectID: UUID(), checkoutPath: "/repo")
        // CVE-2026-1: the CNA says < 3.0.0 for every line, GHSA fixes the 1.x line in 1.1.17.
        let record = try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "brace-expansion", fixedBelow: "3.0.0"))
        try h.db.replaceAffected(cveID: record.summary.id, rows: [
            AffectedPackage(ecosystem: .npm, package: "brace-expansion", purl: "pkg:npm/brace-expansion",
                            ranges: [VersionRangeSpec(events: [.introduced("0"), .fixed("1.1.17")])], fixedVersions: ["1.1.17"], source: .ghsa),
            AffectedPackage(ecosystem: .npm, package: "brace-expansion", purl: "pkg:npm/brace-expansion",
                            ranges: [VersionRangeSpec(events: [.introduced("2.0.0"), .fixed("2.1.3")])], fixedVersions: ["2.1.3"], source: .ghsa),
        ])
        // CVE-2026-2: a product-only CNA range < 11.0.1, nothing else.
        _ = try h.store(EngineHarness.npmRecord(id: "CVE-2026-2", package: "minimatch", fixedBelow: "11.0.1"))
        try h.db.replaceAffected(cveID: "CVE-2026-2", rows: [
            AffectedPackage(vendor: "isaacs", product: "minimatch", ranges: [VersionRangeSpec(events: [.introduced("0"), .fixed("11.0.1")])],
                            fixedVersions: ["11.0.1"], source: .cna),
        ])

        func finding(_ cve: String, _ pkg: String, _ version: String, fixed: String, status: FindingStatus = .open) -> Finding {
            var f = Finding(scope: scope, vulnID: cve, cveID: cve, ecosystem: .npm, package: pkg, installed: version,
                            source: "pnpm-lock.yaml", fixed: fixed, fixSource: .ghsa)
            f.status = status
            return f
        }
        let fixedLine = finding("CVE-2026-1", "brace-expansion", "1.1.21", fixed: "2.1.3")
        let stillHit = finding("CVE-2026-1", "brace-expansion", "2.0.2", fixed: "2.1.3")
        let crossLine = finding("CVE-2026-2", "minimatch", "3.1.5", fixed: "11.0.1")
        let agentOn = finding("CVE-2026-1", "brace-expansion", "2.1.7", fixed: "3.0.0", status: .fixing)
        for f in [fixedLine, stillHit, crossLine, agentOn] { try h.db.upsertFinding(f) }

        let result = await h.engine.recheckStoredFindings()
        XCTAssertEqual(result.checked, 4)
        XCTAssertEqual(result.notAffected, [fixedLine.id])
        let ignored = try XCTUnwrap(h.db.finding(id: fixedLine.id))
        XCTAssertEqual(ignored.status, .ignored)
        XCTAssertTrue(ignored.ignoreReason?.hasPrefix("Not affected: GHSA's ranges put brace-expansion 1.1.21 outside") ?? false, ignored.ignoreReason ?? "")
        XCTAssertEqual(h.db.finding(id: stillHit.id)?.status, .open)
        XCTAssertEqual(h.db.finding(id: stillHit.id)?.fixed, "2.1.3")
        let possible = try XCTUnwrap(h.db.finding(id: crossLine.id))
        XCTAssertTrue(possible.possible)
        XCTAssertNil(possible.fixed, "a name-only match never offers another major line")
        XCTAssertEqual(h.db.finding(id: agentOn.id)?.status, .fixing, "an agent's finding keeps its status")

        // Once per revision.
        try h.db.setFindingStatus(id: fixedLine.id, status: .open)
        let again = await h.engine.recheckStoredFindings()
        XCTAssertEqual(again.checked, 0)
        XCTAssertEqual(h.db.recheckedMatcherRevision(), Matcher.revision)
    }
}
