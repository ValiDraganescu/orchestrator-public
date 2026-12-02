import XCTest
import OrchestratorCore
import OrchestratorShared
@testable import OrchestratorSecurity

/// The `cve_*` MCP surface over a real database (temp file) with fake
/// hooks — no terminals, no network, no Grok.
@MainActor
final class SecurityControlHandlersTests: XCTestCase {
    private var db: SecurityDatabase!
    private let projectID = UUID()
    private let otherProjectID = UUID()
    private let sessionID = UUID()
    private let main = "/Users/me/git/app"
    private let worktree = "/Users/me/git/app-worktrees/feature-x"
    private var callerCwd: String?
    private var liveVulns: [OSVVulnerability] = []
    private var liveError: String?
    private var liveCalls: [(Ecosystem, String, String)] = []
    private var ignoreCalls: [(String, String, Int)] = []
    private var mitigateCalls: [(String, String, String?)] = []
    /// The caller checkout's branch delta the hook returns.
    private var deltas: [String: CheckoutDelta] = [:]
    /// A real (temp) checkout counted as one of the project's, for writes.
    private var tempCheckout: String?
    private var reportRuns: [(String, Bool)] = []
    private var reportToReturn: FieldReport?

    override func setUp() async throws {
        db = try makeDatabase()
        callerCwd = worktree + "/src"
    }

    // MARK: Fixtures

    private var hooks: SecurityHandlerHooks {
        let main = main, worktree = worktree, projectID = projectID
        let cwd = callerCwd
        let deltas = deltas
        let temp = tempCheckout
        let vulns = liveVulns
        let liveError = liveError
        let report = reportToReturn
        return SecurityHandlerHooks(
            callerCwd: { _ in cwd },
            projectCheckouts: { pid in pid == projectID ? [main, worktree] + (temp.map { [$0] } ?? []) : [] },
            fieldReport: { id, refresh in
                await MainActor.run { self.reportRuns.append((id, refresh)) }
                return report
            },
            checkPackageLive: { eco, name, version in
                await MainActor.run { self.liveCalls.append((eco, name, version)) }
                if let liveError { throw CommandError(liveError) }
                return vulns
            },
            ignore: nil,
            checkoutDelta: { path in deltas[path] }
        )
    }

    private var handlers: SecurityCommandHandlers { SecurityControlHandlers.make(database: db, hooks: hooks) }

    private func ctx(_ sid: UUID? = nil, project: UUID? = nil) -> CommandContext {
        CommandContext(projectID: project ?? projectID, sessionID: sid ?? sessionID)
    }

    private func req(_ cmd: String, _ args: [String: Any] = [:]) -> Request {
        Request(cmd: cmd, args: args.mapValues(AnyCodable.init))
    }

    private func dict(_ v: AnyCodable?) throws -> [String: Any] {
        try XCTUnwrap(v?.value as? [String: Any])
    }

    private func expectError<T>(_ body: @autoclosure () async throws -> T, contains fragment: String,
                                file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await body()
            XCTFail("expected an error containing '\(fragment)'", file: file, line: line)
        } catch let e as CommandError {
            XCTAssertTrue(e.message.contains(fragment), "got '\(e.message)'", file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }

    private func undiciRecord() throws -> CVERecord {
        CVERecord(summary: CVESummary(id: "CVE-2025-22150", publishedAt: Date(timeIntervalSince1970: 1_737_000_000),
                                      updatedAt: Date(timeIntervalSince1970: 1_737_100_000), title: "Use of insufficiently random values in undici",
                                      summary: "undici uses Math.random() for multipart boundaries.", cvssScore: 6.8, severity: .medium,
                                      solutions: "Upgrade to 6.21.1 or 5.28.5.", references: ["https://github.com/nodejs/undici/security/advisories/GHSA-c76h-2ccp-4975"]),
                  affected: [AffectedPackage(ecosystem: .npm, package: "undici", vendor: "nodejs", product: "undici",
                                             ranges: [VersionRangeSpec(events: [.introduced("6.0.0"), .fixed("6.21.1")])],
                                             fixedVersions: ["6.21.1"], source: .cna)],
                  raw: Data("{}".utf8))
    }

    private func nextRecord() throws -> CVERecord {
        CVERecord(summary: CVESummary(id: "CVE-2025-29927", publishedAt: Date(timeIntervalSince1970: 1_742_500_000),
                                      updatedAt: Date(timeIntervalSince1970: 1_742_600_000), title: "Authorization Bypass in Next.js Middleware",
                                      summary: "Next.js middleware can be skipped.", cvssScore: 9.1, severity: .critical,
                                      kevAddedAt: Date(timeIntervalSince1970: 1_742_700_000), epss: 0.62, epssPercentile: 0.98),
                  affected: [AffectedPackage(ecosystem: .npm, package: "next", vendor: "vercel", product: "next.js",
                                             ranges: [VersionRangeSpec(events: [.introduced("15.0.0"), .fixed("15.2.3")])],
                                             fixedVersions: ["15.2.3"], source: .cna)],
                  raw: Data("{}".utf8))
    }

    /// Main's report: undici (open) and next (KEV, fixing); another
    /// project's next; a lodash version the worktree's branch brings in.
    @discardableResult
    private func seedFindings() throws -> (main: Finding, kev: Finding, other: Finding, introduced: Finding) {
        try db.upsert(undiciRecord())
        try db.upsert(nextRecord())
        try db.markKEV(cveID: "CVE-2025-29927", addedAt: Date(timeIntervalSince1970: 1_742_700_000), dueAt: nil, ransomware: false)
        try db.setEPSS(cveID: "CVE-2025-29927", epss: 0.62, percentile: 0.98)
        let mainScope = InventoryScope.checkout(projectID: projectID, checkoutPath: main)
        let undici = Finding(scope: mainScope, vulnID: "GHSA-c76h-2ccp-4975", cveID: "CVE-2025-22150",
                             ecosystem: .npm, package: "undici", installed: "6.19.8", source: "pnpm-lock.yaml", depPath: "next › undici",
                             fixed: "6.21.1", fixSource: .ghsa)
        let next = Finding(scope: mainScope, vulnID: "CVE-2025-29927", cveID: "CVE-2025-29927",
                           ecosystem: .npm, package: "next", installed: "15.1.0", source: "pnpm-lock.yaml", direct: true,
                           fixed: "15.2.3", fixSource: .cnaRange, status: .fixing, agentSessionID: UUID())
        let other = Finding(scope: .checkout(projectID: otherProjectID, checkoutPath: "/elsewhere"), vulnID: "CVE-2025-29927", cveID: "CVE-2025-29927",
                            ecosystem: .npm, package: "next", installed: "15.1.0", source: "package-lock.json")
        for f in [undici, next, other] { try db.upsertFinding(f) }
        let lodash = Finding(scope: .checkout(projectID: projectID, checkoutPath: worktree), vulnID: "GHSA-35jh-r3h4-6jhm", cveID: nil,
                             ecosystem: .npm, package: "lodash", installed: "4.17.20", source: "pnpm-lock.yaml", direct: true,
                             fixed: "4.17.21", fixSource: .osv)
        deltas[worktree] = CheckoutDelta(projectID: projectID, checkoutPath: worktree, branch: "feature-x", mainRef: "origin/main",
                                         base: "abc123", introduced: [lodash], resolves: [undici.id])
        return (undici, next, other, lodash)
    }

    // MARK: cve_project_findings

    func testProjectFindingsAreMainsReportPlusTheCallersBranch() async throws {
        let seeded = try seedFindings()
        let out = try dict(await handlers.projectFindings(req("cve_project_findings"), ctx()))
        let findings = try XCTUnwrap(out["findings"] as? [[String: Any]])
        XCTAssertEqual(findings.map { $0["id"] as? String }, ["CVE-2025-29927|npm|next|15.1.0", "GHSA-c76h-2ccp-4975|npm|undici|6.19.8"],
                       "main's report, KEV first, never another project's; ids without project and checkout")
        let f = findings[1]
        XCTAssertEqual(f["cve"] as? String, "CVE-2025-22150")
        XCTAssertEqual(f["fixed"] as? String, "6.21.1")
        XCTAssertNil(f["fix_source"], "OSV / GHSA is the default and not repeated")
        XCTAssertEqual(f["severity"] as? String, "medium")
        XCTAssertNil(f["status"], "open is the default")
        XCTAssertNil(f["dep_path"], "only with detail")
        XCTAssertNil(f["checkout"])
        let kev = findings[0]
        XCTAssertEqual(kev["kev"] as? Bool, true)
        XCTAssertEqual(kev["agent"] as? String, seeded.kev.agentSessionID?.uuidString)
        XCTAssertNil(kev["epss"])

        let detailed = try dict(await handlers.projectFindings(req("cve_project_findings", ["detail": true, "package": "UNDICI"]), ctx()))
        let row = try XCTUnwrap((detailed["findings"] as? [[String: Any]])?.first)
        XCTAssertEqual((detailed["findings"] as? [[String: Any]])?.count, 1, "package narrows")
        XCTAssertEqual(row["dep_path"] as? String, "next › undici")

        let branch = try XCTUnwrap(out["branch"] as? [String: Any], "the caller's worktree delta")
        XCTAssertEqual(branch["checkout"] as? String, worktree)
        XCTAssertEqual(branch["branch"] as? String, "feature-x")
        XCTAssertEqual(branch["against"] as? String, "origin/main")
        XCTAssertEqual((branch["introduced"] as? [[String: Any]])?.map { ($0["id"] as? String)?.contains("|lodash|") }, [true])
        XCTAssertEqual(branch["resolves"] as? [String], ["GHSA-c76h-2ccp-4975|npm|undici|6.19.8"])
    }

    func testProjectFindingsLimitCountsTheRest() async throws {
        try seedFindings()
        let out = try dict(await handlers.projectFindings(req("cve_project_findings", ["limit": 1]), ctx()))
        XCTAssertEqual((out["findings"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(out["count"] as? Int, 2)
        XCTAssertEqual(out["more"] as? String, "1 more not shown (1 medium); narrow with package, or raise limit")
    }

    func testProjectFindingsWithoutACallerCwdHaveNoBranch() async throws {
        try seedFindings()
        callerCwd = nil
        let out = try dict(await handlers.projectFindings(req("cve_project_findings"), ctx()))
        XCTAssertNil(out["branch"])
        XCTAssertEqual((out["findings"] as? [[String: Any]])?.count, 2)
    }

    func testProjectFindingsAcceptAnExplicitCheckoutAndRefuseAForeignOne() async throws {
        try seedFindings()
        let out = try dict(await handlers.projectFindings(req("cve_project_findings", ["checkout": main + "/"]), ctx()))
        XCTAssertNil(out["branch"], "the main checkout has no delta computed here")
        XCTAssertEqual((out["findings"] as? [[String: Any]])?.count, 2, "the report does not depend on the checkout")
        await expectError(try await handlers.projectFindings(req("cve_project_findings", ["checkout": "/elsewhere"]), ctx()),
                          contains: "not a checkout of this project")
    }

    func testProjectFindingsHideClosedOnesUnlessAsked() async throws {
        let seeded = try seedFindings()
        try db.ignoreFinding(id: seeded.main.id, reason: "dev only", reviewAt: Date().addingTimeInterval(86_400))
        let hidden = try dict(await handlers.projectFindings(req("cve_project_findings"), ctx()))
        XCTAssertEqual((hidden["findings"] as? [[String: Any]])?.map { $0["id"] as? String }, [SecurityControlHandlers.findingRef(seeded.kev)])
        let shown = try dict(await handlers.projectFindings(req("cve_project_findings", ["include_closed": true]), ctx()))
        let f = try XCTUnwrap((shown["findings"] as? [[String: Any]])?.first { $0["id"] as? String == SecurityControlHandlers.findingRef(seeded.main) })
        XCTAssertEqual(f["status"] as? String, "ignored")
        XCTAssertEqual(f["ignore_reason"] as? String, "dev only")
        XCTAssertNotNil(f["review_at"])
    }

    func testCheckoutContainingPicksTheDeepestAncestor() {
        let nested = ["/a", "/a/worktrees/x"]
        XCTAssertEqual(SecurityControlHandlers.checkoutContaining("/a/worktrees/x/src", in: nested), "/a/worktrees/x")
        XCTAssertEqual(SecurityControlHandlers.checkoutContaining("/a/src", in: nested), "/a")
        XCTAssertEqual(SecurityControlHandlers.checkoutContaining("/a", in: nested), "/a")
        XCTAssertNil(SecurityControlHandlers.checkoutContaining("/ab/src", in: nested), "a sibling with the same prefix is not inside")
    }

    // MARK: cve_get

    func testGetReturnsTheRecordWithAffectedFixesAndFieldReport() async throws {
        try seedFindings()
        try db.putFieldReport(FieldReport(cveID: "CVE-2025-22150", effort: "low", costUSD: 0.2, xPostCount: 3,
                                          structured: FieldReport.Structured(summary: "Fixed in 6.21.1", fix: .init(versions: ["6.21.1"], confirmedBy: .maintainer)),
                                          text: "Maintainers confirmed…"))
        let out = try dict(await handlers.get(req("cve_get", ["id": "cve-2025-22150"]), ctx()))
        XCTAssertEqual(out["id"] as? String, "CVE-2025-22150", "ids are case-insensitive")
        XCTAssertEqual(out["kind"] as? String, "cve")
        XCTAssertEqual(out["severity"] as? String, "medium")
        XCTAssertEqual(out["cvss_score"] as? Double, 6.8)
        XCTAssertNil(out["kev"], "flags appear only when set")
        XCTAssertEqual(out["fixed_versions"] as? [String], ["6.21.1"])
        XCTAssertEqual(out["solutions"] as? String, "Upgrade to 6.21.1 or 5.28.5.")
        let affected = try XCTUnwrap(out["affected"] as? [String])
        XCTAssertTrue(affected.contains { $0.hasSuffix("undici: >=6.0.0 <6.21.1") }, "\(affected)")
        let report = try XCTUnwrap(out["field_report"] as? [String: Any])
        XCTAssertEqual(report["untrusted"] as? Bool, true)
        XCTAssertEqual(report["summary"] as? String, "Fixed in 6.21.1")
        XCTAssertEqual(report["fix_versions"] as? [String], ["6.21.1"])
        XCTAssertNil(report["text"], "the full text only travels framed, through cve_field_report")
    }

    /// cve_get for undici's CVE-2026-1528 was 45 Red Hat product rows and
    /// every GHSA range eleven times over: one line per distinct range,
    /// vendor products counted unless `package` names one.
    func testAffectedLinesAreOnePerRangeWithVendorRowsCounted() {
        let ghsa = AffectedPackage(ecosystem: .npm, package: "undici", ranges: [VersionRangeSpec(events: [.introduced("7.0.0"), .fixed("7.24.0")])],
                                   fixedVersions: ["7.24.0"], source: .ghsa)
        let cna = AffectedPackage(vendor: "uuidjs", product: "uuid", ranges: [VersionRangeSpec(events: [.introduced("0"), .lastAffected("5.0.7")])], source: .cna)
        let adp = (0..<45).map { AffectedPackage(package: "rhdh/hub-\($0)", vendor: "Red Hat", fixedVersions: ["17\($0)"], source: .adp) }
        let out = SecurityControlHandlers.affectedLines([cna, ghsa, ghsa] + adp, package: nil)
        XCTAssertEqual(out.lines, ["ghsa npm/undici: >=7.0.0 <7.24.0", "cna uuidjs uuid (product): <=5.0.7"])
        XCTAssertEqual(out.fixedVersions, ["7.24.0"])
        XCTAssertEqual(out.hiddenNote, "45 vendor product entries (adp) left out; pass package to see the ones naming it")
        let only = SecurityControlHandlers.affectedLines([cna, ghsa] + adp, package: "undici")
        XCTAssertEqual(only.lines, ["ghsa npm/undici: >=7.0.0 <7.24.0"])
        XCTAssertEqual(SecurityControlHandlers.rangeText(VersionRangeSpec(events: [.introduced("0"), .fixed("1.1.17"), .introduced("2.0.0"), .fixed("2.1.3")])),
                       "<1.1.17; >=2.0.0 <2.1.3")
        XCTAssertEqual(SecurityControlHandlers.rangeText(VersionRangeSpec(events: [.introduced("0")])), "all")
    }

    func testGetValidatesTheIdAndReportsUnknownOnes() async throws {
        await expectError(try await handlers.get(req("cve_get"), ctx()), contains: "id required")
        await expectError(try await handlers.get(req("cve_get", ["id": "CVE-1999-0001"]), ctx()), contains: "not in the local store")
        await expectError(try await handlers.get(req("cve_get", ["id": "GHSA-xxxx-yyyy-zzzz"]), ctx()), contains: "no advisory")
    }

    func testGetReturnsAStoredAdvisory() async throws {
        try seedFindings()
        let raw = try MatchingFixtures.data("GHSA-c76h-2ccp-4975.json")
        try db.upsertAdvisory(StoredAdvisory(id: "GHSA-c76h-2ccp-4975", aliases: ["CVE-2025-22150"], summary: "undici boundary", rawJSON: raw))
        let out = try dict(await handlers.get(req("cve_get", ["id": "GHSA-c76h-2ccp-4975"]), ctx()))
        XCTAssertEqual(out["kind"] as? String, "advisory")
        XCTAssertEqual(out["cve_id"] as? String, "CVE-2025-22150")
        XCTAssertEqual((out["cve"] as? [String: Any])?["title"] as? String, "Use of insufficiently random values in undici")
        XCTAssertTrue((out["affected"] as? [String])?.contains { $0.contains("<6.21.1") } ?? false)
        XCTAssertTrue((out["fixed_versions"] as? [String])?.contains("6.21.1") ?? false)
    }

    // MARK: cve_search

    func testSearchByTextPackageKEVAndSince() async throws {
        try seedFindings()
        let byText = try dict(await handlers.search(req("cve_search", ["text": "middleware"]), ctx()))
        XCTAssertEqual((byText["records"] as? [[String: Any]])?.map { $0["id"] as? String }, ["CVE-2025-29927"])
        let row = try XCTUnwrap((byText["records"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["severity"] as? String, "critical")
        XCTAssertEqual(row["kev"] as? Bool, true)
        XCTAssertEqual(row["packages"] as? [String], ["next (npm)"])
        XCTAssertEqual(row["fixed_versions"] as? [String], ["15.2.3"])

        let byPackage = try dict(await handlers.search(req("cve_search", ["package": "undici"]), ctx()))
        XCTAssertEqual((byPackage["records"] as? [[String: Any]])?.map { $0["id"] as? String }, ["CVE-2025-22150"])

        let kev = try dict(await handlers.search(req("cve_search", ["kev_only": true]), ctx()))
        XCTAssertEqual((kev["records"] as? [[String: Any]])?.map { $0["id"] as? String }, ["CVE-2025-29927"])

        let byVendor = try dict(await handlers.search(req("cve_search", ["vendor": "nodejs"]), ctx()))
        XCTAssertEqual((byVendor["records"] as? [[String: Any]])?.map { $0["id"] as? String }, ["CVE-2025-22150"])

        let recent = try dict(await handlers.search(req("cve_search", ["since": "2025-03-01"]), ctx()))
        XCTAssertEqual((recent["records"] as? [[String: Any]])?.map { $0["id"] as? String }, ["CVE-2025-29927"])
        let both = try dict(await handlers.search(req("cve_search", ["since": "2025-01-01", "limit": 1]), ctx()))
        XCTAssertEqual(both["count"] as? Int, 1)
        XCTAssertEqual(both["limit"] as? Int, 1)
    }

    func testSearchValidatesItsArguments() async throws {
        await expectError(try await handlers.search(req("cve_search"), ctx()), contains: "at least one of")
        await expectError(try await handlers.search(req("cve_search", ["since": "yesterday"]), ctx()), contains: "since must be")
        await expectError(try await handlers.search(req("cve_search", ["text": "x", "limit": 0]), ctx()), contains: "limit must be")
    }

    func testParseSinceSpans() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(try SecurityControlHandlers.parseSince(AnyCodable("24h"), now: now), now.addingTimeInterval(-86_400))
        XCTAssertEqual(try SecurityControlHandlers.parseSince(AnyCodable("7d"), now: now), now.addingTimeInterval(-7 * 86_400))
        XCTAssertEqual(try SecurityControlHandlers.parseSince(AnyCodable("2w"), now: now), now.addingTimeInterval(-14 * 86_400))
        XCTAssertEqual(try SecurityControlHandlers.parseSince(AnyCodable("2026-10-01T00:00:00Z"), now: now), Date(timeIntervalSince1970: 1_790_812_800))
        XCTAssertEqual(try SecurityControlHandlers.parseSince(AnyCodable("2026-10-01"), now: now), Date(timeIntervalSince1970: 1_790_812_800))
        XCTAssertNil(try SecurityControlHandlers.parseSince(nil, now: now))
    }

    // MARK: cve_check_package

    func testCheckPackageMergesTheStoreAndLiveOSV() async throws {
        try seedFindings()
        liveVulns = [try MatchingFixtures.vuln("GHSA-c76h-2ccp-4975")]
        let out = try dict(await handlers.checkPackage(req("cve_check_package", ["ecosystem": "node", "name": "undici", "version": "6.19.8"]), ctx()))
        XCTAssertEqual(out["ecosystem"] as? String, "npm", "aliases map to OSV's name")
        XCTAssertEqual(out["live_osv"] as? Bool, true)
        XCTAssertEqual(liveCalls.count, 1)
        XCTAssertEqual(liveCalls.first?.0, .npm)
        let vulns = try XCTUnwrap(out["vulnerabilities"] as? [[String: Any]])
        XCTAssertEqual(vulns.count, 1, "OSV's advisory replaces the store's CNA row for the same CVE: \(vulns)")
        let v = vulns[0]
        XCTAssertEqual(v["id"] as? String, "GHSA-c76h-2ccp-4975")
        XCTAssertEqual(v["cve_id"] as? String, "CVE-2025-22150")
        XCTAssertEqual(v["fixed"] as? String, "6.21.1")
        XCTAssertNil(v["fix_source"], "OSV / GHSA is the default and not repeated")
        XCTAssertEqual(v["from"] as? String, "osv")
        XCTAssertEqual(v["severity"] as? String, "medium")
        XCTAssertNil(v["kev"], "flags appear only when set")

        let clean = try dict(await handlers.checkPackage(req("cve_check_package", ["ecosystem": "npm", "name": "undici", "version": "6.21.1"]), ctx()))
        XCTAssertEqual(clean["count"] as? Int, 0)
    }

    func testCheckPackageFallsBackToTheStoreWhenOSVFails() async throws {
        try seedFindings()
        liveError = "osv: HTTP 503"
        let out = try dict(await handlers.checkPackage(req("cve_check_package", ["ecosystem": "npm", "name": "next", "version": "15.1.0"]), ctx()))
        XCTAssertEqual(out["live_osv"] as? Bool, false)
        XCTAssertEqual(out["osv_error"] as? String, "osv: HTTP 503")
        let vulns = try XCTUnwrap(out["vulnerabilities"] as? [[String: Any]])
        XCTAssertEqual(vulns.map { $0["id"] as? String }, ["CVE-2025-29927"])
        XCTAssertEqual(vulns[0]["from"] as? String, "store")
        XCTAssertEqual(vulns[0]["fixed"] as? String, "15.2.3")
        XCTAssertEqual(vulns[0]["fix_source"] as? String, "cnaRange")
        XCTAssertEqual(vulns[0]["kev"] as? Bool, true)
    }

    func testCheckPackageValidatesItsArguments() async throws {
        await expectError(try await handlers.checkPackage(req("cve_check_package", ["name": "a", "version": "1"]), ctx()), contains: "ecosystem required")
        await expectError(try await handlers.checkPackage(req("cve_check_package", ["ecosystem": "npm", "version": "1"]), ctx()), contains: "name required")
        await expectError(try await handlers.checkPackage(req("cve_check_package", ["ecosystem": "npm", "name": "a"]), ctx()), contains: "version required")
        XCTAssertTrue(liveCalls.isEmpty)
    }

    // MARK: cve_field_report

    func testFieldReportReturnsTheCacheFramedAsUntrusted() async throws {
        try seedFindings()
        let text = "## Summary\nFixed in 6.21.1 per https://x.com/nodejs/status/1\n```json\n{\"summary\":\"Fixed in 6.21.1\",\"fix\":{\"versions\":[\"6.21.1\"],\"confirmedBy\":\"maintainer\"}}\n```"
        try db.putFieldReport(FieldReports.report(cveID: "CVE-2025-22150", answer: FieldReportAnswer(text: text, sessionID: "abc", costUSD: 0.21, durationMS: 42_000, runFolder: "/runs/1"),
                                                  recordUpdatedAt: nil, now: Date(timeIntervalSince1970: 1_800_000_000)))
        let out = try dict(await handlers.fieldReport(req("cve_field_report", ["id": "CVE-2025-22150"]), ctx()))
        XCTAssertEqual(out["cached"] as? Bool, true)
        XCTAssertEqual(out["refreshed"] as? Bool, false)
        XCTAssertTrue(reportRuns.isEmpty, "a cached report is not re-run without refresh")
        let report = try XCTUnwrap(out["report"] as? [String: Any])
        XCTAssertEqual(report["summary"] as? String, "Fixed in 6.21.1")
        XCTAssertEqual(report["x_posts"] as? Int, 1)
        XCTAssertEqual(report["cost_usd"] as? Double, 0.21)
        let framed = try XCTUnwrap(out["framed"] as? String)
        XCTAssertTrue(framed.hasPrefix("Field report for CVE-2025-22150 (Grok, 2027-01-15T08:00:00.000Z · effort low · 1 X posts cited · $0.210 · 42 s)"), framed)
        XCTAssertTrue(framed.contains("grok_session_id: abc"))
        XCTAssertTrue(framed.contains("\n\(SecurityControlHandlers.fieldReportBegin)\n\(text)\n\(SecurityControlHandlers.fieldReportEnd)\n"))
        XCTAssertTrue(framed.hasSuffix("Run folder: /runs/1"))
    }

    func testFieldReportRefreshGoesThroughTheHook() async throws {
        try seedFindings()
        reportToReturn = FieldReport(cveID: "CVE-2025-22150", text: "fresh text")
        let out = try dict(await handlers.fieldReport(req("cve_field_report", ["id": "CVE-2025-22150", "refresh": true]), ctx()))
        XCTAssertEqual(reportRuns.map(\.0), ["CVE-2025-22150"])
        XCTAssertEqual(reportRuns.map(\.1), [true])
        XCTAssertEqual(out["cached"] as? Bool, false)
        XCTAssertEqual(out["refreshed"] as? Bool, true)
        XCTAssertTrue((out["framed"] as? String ?? "").contains("fresh text"))
        // No cache and no refresh: the hook runs once (it applies the budget).
        reportToReturn = nil
        let none = try dict(await handlers.fieldReport(req("cve_field_report", ["id": "CVE-2025-29927"]), ctx()))
        XCTAssertEqual(reportRuns.last?.0, "CVE-2025-29927")
        XCTAssertEqual(reportRuns.last?.1, false)
        XCTAssertTrue(none["report"] is NSNull)
        XCTAssertNil(none["framed"])
    }

    func testFieldReportRequiresACVEId() async throws {
        await expectError(try await handlers.fieldReport(req("cve_field_report"), ctx()), contains: "id required")
        await expectError(try await handlers.fieldReport(req("cve_field_report", ["id": "GHSA-c76h-2ccp-4975"]), ctx()), contains: "must be a CVE id")
    }

    // MARK: cve_ignore

    func testIgnoreMarksTheFindingWithReasonAndReviewDate() async throws {
        let seeded = try seedFindings()
        let before = Date()
        let out = try dict(await handlers.ignore(req("cve_ignore", ["finding_id": "GHSA-c76h-2ccp-4975|npm|undici|6.19.8", "reason": "multipart never used", "review_in_days": 14]), ctx()))
        let f = try XCTUnwrap(out["finding"] as? [String: Any])
        XCTAssertEqual(f["status"] as? String, "ignored")
        XCTAssertEqual(f["ignore_reason"] as? String, "multipart never used")
        let stored = try XCTUnwrap(db.finding(id: seeded.main.id))
        XCTAssertEqual(stored.status, .ignored)
        let review = try XCTUnwrap(stored.reviewAt)
        XCTAssertEqual(review.timeIntervalSince(before), 14 * 86_400, accuracy: 5)
    }

    func testIgnoreValidatesAndStaysInsideTheProject() async throws {
        let seeded = try seedFindings()
        await expectError(try await handlers.ignore(req("cve_ignore", ["reason": "x"]), ctx()), contains: "finding_id required")
        await expectError(try await handlers.ignore(req("cve_ignore", ["finding_id": seeded.main.id]), ctx()), contains: "reason required")
        await expectError(try await handlers.ignore(req("cve_ignore", ["finding_id": seeded.main.id, "reason": "x", "review_in_days": 0]), ctx()), contains: "review_in_days must be")
        await expectError(try await handlers.ignore(req("cve_ignore", ["finding_id": seeded.main.id, "reason": "x", "review_in_days": 1000]), ctx()), contains: "review_in_days must be")
        await expectError(try await handlers.ignore(req("cve_ignore", ["finding_id": "nope", "reason": "x"]), ctx()), contains: "no finding")
        await expectError(try await handlers.ignore(req("cve_ignore", ["finding_id": seeded.other.id, "reason": "x"]), ctx()), contains: "another project")
        XCTAssertEqual(db.finding(id: seeded.main.id)?.status, .open)
        XCTAssertEqual(db.finding(id: seeded.other.id)?.status, .open)
    }

    func testIgnoreUsesTheHookWhenTheAppInstallsOne() async throws {
        let seeded = try seedFindings()
        var hooked = hooks
        hooked.ignore = { id, reason, days in
            await MainActor.run { self.ignoreCalls.append((id, reason, days)) }
        }
        let custom = SecurityControlHandlers.make(database: db, hooks: hooked)
        _ = try await custom.ignore(req("cve_ignore", ["finding_id": seeded.main.id, "reason": "handled upstream"]), ctx())
        XCTAssertEqual(ignoreCalls.count, 1)
        XCTAssertEqual(ignoreCalls.first?.1, "handled upstream")
        XCTAssertEqual(ignoreCalls.first?.2, SecurityControlHandlers.defaultReviewInDays)
        XCTAssertEqual(db.finding(id: seeded.main.id)?.status, .open, "the hook owns the write")
    }

    // MARK: Seam

    // MARK: cve_mitigate

    /// Main's finding, and a real (temp) checkout the caller works in.
    private func seedFindingWithTempCheckout() throws -> (finding: Finding, checkout: String) {
        let checkout = FileManager.default.temporaryDirectory.appendingPathComponent("mitigate-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: checkout, withIntermediateDirectories: true)
        tempCheckout = checkout
        callerCwd = checkout
        try db.upsert(undiciRecord())
        let f = Finding(scope: .checkout(projectID: projectID, checkoutPath: main), vulnID: "GHSA-c76h-2ccp-4975", cveID: "CVE-2025-22150",
                        ecosystem: .npm, package: "undici", installed: "6.19.8", source: "pnpm-lock.yaml", status: .fixing, agentSessionID: UUID())
        try db.upsertFinding(f)
        return (f, checkout)
    }

    func testMitigateWritesTheCallersCheckoutFileAndLeavesTheReportToMain() async throws {
        let (f, checkout) = try seedFindingWithTempCheckout()
        defer { try? FileManager.default.removeItem(atPath: checkout) }
        let out = try dict(await handlers.mitigate(req("cve_mitigate", ["finding_id": f.id, "note": "multipart disabled in config/http.ts"]), ctx()))
        XCTAssertEqual(out["file"] as? String, checkout + "/.orchestrator/security-mitigations.json")
        XCTAssertEqual(db.finding(id: f.id)?.status, .fixing, "main's report changes when main has the file, not now")
        let entries = try MitigationsFile.read(checkoutPath: checkout)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.vulnID, "CVE-2025-22150", "the CVE id when the finding has one")
        XCTAssertEqual(entries.first?.package, "undici")
        XCTAssertEqual(entries.first?.version, "6.19.8")
        XCTAssertNotNil(Mitigation.match(entries, finding: f))
    }

    func testMitigateValidatesAndStaysInsideTheProject() async throws {
        let seeded = try seedFindings()
        await expectError(try await handlers.mitigate(req("cve_mitigate", ["note": "x"]), ctx()), contains: "finding_id required")
        await expectError(try await handlers.mitigate(req("cve_mitigate", ["finding_id": seeded.main.id]), ctx()), contains: "note required")
        await expectError(try await handlers.mitigate(req("cve_mitigate", ["finding_id": "nope", "note": "x"]), ctx()), contains: "no finding")
        await expectError(try await handlers.mitigate(req("cve_mitigate", ["finding_id": seeded.other.id, "note": "x"]), ctx()), contains: "another project")
        let mac = Finding(scope: .thisMac, vulnID: "CVE-2025-22150", cveID: "CVE-2025-22150", ecosystem: .homebrew, package: "undici", installed: "1", source: "homebrew")
        try db.upsertFinding(mac)
        await expectError(try await handlers.mitigate(req("cve_mitigate", ["finding_id": mac.id, "note": "x"]), ctx()), contains: "another project") // This Mac has no project
        callerCwd = nil
        await expectError(try await handlers.mitigate(req("cve_mitigate", ["finding_id": seeded.main.id, "note": "x"]), ctx()), contains: "no checkout")
        XCTAssertEqual(db.finding(id: seeded.main.id)?.status, .open)
    }

    func testMitigateUsesTheHookWithTheCallersCheckout() async throws {
        let seeded = try seedFindings()
        var hooked = hooks
        hooked.mitigate = { id, note, checkout in
            await MainActor.run { self.mitigateCalls.append((id, note, checkout)) }
            return "/somewhere/.orchestrator/security-mitigations.json"
        }
        let custom = SecurityControlHandlers.make(database: db, hooks: hooked)
        let out = try dict(await custom.mitigate(req("cve_mitigate", ["finding_id": seeded.main.id, "note": "guarded"]), ctx()))
        XCTAssertEqual(mitigateCalls.count, 1)
        XCTAssertEqual(mitigateCalls.first?.1, "guarded")
        XCTAssertEqual(mitigateCalls.first?.2, worktree, "the checkout the caller runs in")
        XCTAssertEqual(out["file"] as? String, "/somewhere/.orchestrator/security-mitigations.json")
    }

    // MARK: cve_fix_opened

    func testFixOpenedLinksThePullRequestAndKeepsTheFindingFixing() async throws {
        let seeded = try seedFindings()
        let url = "https://github.com/acme/app/pull/42"
        let out = try dict(await handlers.fixOpened(req("cve_fix_opened", ["finding_id": seeded.main.id, "pr_url": url]), ctx()))
        let wire = try XCTUnwrap(out["finding"] as? [String: Any])
        XCTAssertEqual(wire["pr_url"] as? String, url)
        XCTAssertEqual(wire["status"] as? String, "fixing")
        XCTAssertEqual(db.finding(id: seeded.main.id)?.prURL, url)
    }

    func testFixOpenedValidates() async throws {
        let seeded = try seedFindings()
        await expectError(try await handlers.fixOpened(req("cve_fix_opened", ["pr_url": "https://x/pull/1"]), ctx()), contains: "finding_id required")
        await expectError(try await handlers.fixOpened(req("cve_fix_opened", ["finding_id": seeded.main.id, "pr_url": "not a url"]), ctx()), contains: "pr_url required")
        await expectError(try await handlers.fixOpened(req("cve_fix_opened", ["finding_id": seeded.other.id, "pr_url": "https://x/pull/1"]), ctx()), contains: "another project")
        try db.ignoreFinding(id: seeded.main.id, reason: "r", reviewAt: nil)
        await expectError(try await handlers.fixOpened(req("cve_fix_opened", ["finding_id": seeded.main.id, "pr_url": "https://x/pull/1"]), ctx()), contains: "not open")
    }
}
