import XCTest
@testable import OrchestratorSecurity

/// The store over the engine: cheap summaries for badges, the query
/// methods for the views, settings persistence.
final class SecurityStoreTests: XCTestCase {
    var h: EngineHarness!
    var store: SecurityStore!
    var defaultsSuite = ""

    @MainActor
    override func setUpWithError() throws {
        h = EngineHarness(db: try makeDatabase())
        defaultsSuite = "SecurityStoreTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuite))
        store = SecurityStore(database: h.db, engine: h.engine, settings: h.settings, projects: h.projects, defaults: defaults)
    }

    override func tearDown() {
        UserDefaults(suiteName: defaultsSuite)?.removePersistentDomain(forName: defaultsSuite)
    }

    @MainActor
    func testSummariesCountOpenFindingsPerProjectAndThisMac() async throws {
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0", cvss: 9.8), kev: true)
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-2", package: "express", introduced: "0", fixedBelow: "5.0.0", cvss: 5.0))
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-3", package: "lodash", fixedBelow: nil, affectedVersions: ["4.17.0"]))
        let p = await h.project(checkouts: ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8"), EngineHarness.npm(main, "express", "4.19.0"), EngineHarness.npm(main, "lodash", "4.17.0")])
        try h.store(EngineHarness.productRecord(id: "CVE-2026-4", vendor: "haxx", product: "curl", affectedVersions: ["8.0.0"], cvss: 5.0))
        h.inventory.set(.thisMac, [InventoryItem(scope: .thisMac, source: "homebrew", ecosystem: .homebrew, name: "express", version: "4.19.0"),
                                   InventoryItem(scope: .thisMac, source: "homebrew", ecosystem: .homebrew, name: "curl", version: "8.0.0")])
        await store.attach()
        await h.engine.rescan(scope: main)
        await h.engine.rescanThisMac()
        await store.refreshSummaries()

        let s = try XCTUnwrap(store.summary(projectID: p.id))
        XCTAssertEqual(s.open, 3)
        XCTAssertEqual(s.worstSeverity, .critical)
        XCTAssertEqual(s.kev, 1)
        XCTAssertEqual(s.noFix, 1)
        XCTAssertEqual(s.possible, 0)
        XCTAssertEqual(store.totalOpen, 4, "Homebrew curl matches haxx/curl; Homebrew express is not npm's express")
        XCTAssertEqual(store.thisMacSummary.open, 1)
        XCTAssertEqual(store.thisMacSummary.worstSeverity, .medium)
        XCTAssertNil(store.summary(projectID: UUID()))
        XCTAssertGreaterThan(store.changeCount, 0)

        // Ignoring one changes the counts through the engine's event.
        let lodash = try XCTUnwrap(h.db.findings(scope: main).first { $0.package == "lodash" })
        await store.ignore(findingID: lodash.id, reason: "not reachable", reviewInDays: 30)
        let twoOpen = await waitUntil { await MainActor.run { self.store.summary(projectID: p.id)?.open == 2 } }
        XCTAssertTrue(twoOpen)
        XCTAssertEqual(store.summary(projectID: p.id)?.ignored, 1)
        XCTAssertEqual(h.db.finding(id: lodash.id)?.reviewAt, EngineHarness.now.addingTimeInterval(30 * 24 * 3600))
        await store.unignore(findingID: lodash.id)
        let threeOpen = await waitUntil { await MainActor.run { self.store.summary(projectID: p.id)?.open == 3 } }
        XCTAssertTrue(threeOpen)
    }

    /// The page's "scanning…" line and disabled Rescan button read
    /// `store.scanning`: reading, then matching the changed rows, then
    /// gone when the scan ends.
    @MainActor
    func testScanningPhasesReachTheStoreAndClearWhenTheScanEnds() async throws {
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0", cvss: 9.8))
        let p = await h.project(checkouts: ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8"), EngineHarness.npm(main, "express", "4.19.0")])
        await store.attach()

        let seen = PhaseLog()
        await h.engine.setEventHandler { event in
            if case .scanning(let scope, let phase) = event, scope == main { seen.append(phase) }
        }
        XCTAssertFalse(store.isScanning(projectID: p.id))
        await h.engine.rescan(scope: main)
        XCTAssertEqual(seen.phases, [ScanPhase.reading, ScanPhase.matching(packages: 2), nil] as [ScanPhase?])

        // Through the store (its own handler, on main).
        await store.attach()
        await h.engine.rescan(scope: main)
        let cleared = await waitUntil { await MainActor.run { self.store.scanning.isEmpty } }
        XCTAssertTrue(cleared)
        XCTAssertFalse(store.isScanning(projectID: p.id))
        XCTAssertFalse(store.isScanning(projectID: nil))
    }

    @MainActor
    func testFeedViewsDetailAndScopeQueries() async throws {
        // "Recent 24 h" reads the wall clock, so the records were updated just now.
        let updated = CVEDate.format(Date().addingTimeInterval(-3600))
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0", cvss: 9.8, updated: updated), kev: true)
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-2", package: "express", introduced: "0", fixedBelow: "5.0.0", cvss: 5.0, updated: updated))
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-4", package: "nothing-installed", introduced: "0", fixedBelow: "1.0.0", updated: updated))
        try h.db.addWatchlistTerm("express")
        let p = await h.project(checkouts: ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8", source: "pnpm-lock.yaml"), EngineHarness.npm(main, "express", "4.19.0", source: "web/package-lock.json")],
                        problems: [ScanProblem(source: "api/go.mod", message: "unreadable")])
        await h.engine.rescan(scope: main)

        let affecting = await store.feed(view: .affectingProjects)
        XCTAssertEqual(Set(affecting.map(\.id)), ["CVE-2026-1", "CVE-2026-2"])
        XCTAssertEqual(affecting.first { $0.id == "CVE-2026-1" }?.projectIDs, [p.id])
        XCTAssertEqual(affecting.first { $0.id == "CVE-2026-1" }?.packages, ["undici 6.19.8 → 7.0.0"])
        let searched = await store.feed(view: .affectingProjects, search: "undici")
        XCTAssertEqual(searched.map(\.id), ["CVE-2026-1"])
        let kev = await store.feed(view: .kev)
        XCTAssertEqual(kev.map(\.id), ["CVE-2026-1"])
        let watchlist = await store.feed(view: .watchlist)
        XCTAssertEqual(watchlist.map(\.id), ["CVE-2026-2"])
        let recent = await store.feed(view: .recent24h)
        XCTAssertEqual(Set(recent.map(\.id)), ["CVE-2026-1", "CVE-2026-2", "CVE-2026-4"])
        let ignored = await store.feed(view: .ignored)
        XCTAssertTrue(ignored.isEmpty)

        let maybeDetail = await store.cveDetail(id: "CVE-2026-1")
        let detail = try XCTUnwrap(maybeDetail)
        XCTAssertEqual(detail.summary.severity, .critical)
        XCTAssertEqual(detail.affected.count, 1)
        XCTAssertEqual(detail.findings.count, 1)
        XCTAssertNil(detail.fieldReport)
        XCTAssertEqual(Set(detail.timeline.map(\.kind)), [.published, .updated, .seen, .kev])
        XCTAssertEqual(detail.timeline.first?.kind, .published)
        let missing = await store.cveDetail(id: "CVE-1999-0")
        XCTAssertNil(missing)

        let findings = await store.findings(projectID: p.id, checkout: "/repo")
        XCTAssertEqual(findings.count, 2)
        let elsewhere = await store.findings(projectID: p.id, checkout: "/elsewhere")
        XCTAssertEqual(elsewhere.count, 0)
        let all = await store.findings(projectID: p.id, checkout: nil)
        XCTAssertEqual(all.count, 2)
        let inventory = await store.inventory(scope: main)
        XCTAssertEqual(inventory.count, 2)
        let lockfiles = await store.lockfiles(scope: main)
        XCTAssertEqual(lockfiles, [
            SecurityLockfile(source: "pnpm-lock.yaml", ecosystem: .npm, count: 1),
            SecurityLockfile(source: "web/package-lock.json", ecosystem: .npm, count: 1),
        ])
        let report = await store.scanReport(scope: main)
        XCTAssertEqual(report.scannedAt, EngineHarness.now)
        XCTAssertEqual(report.problems, [ScanProblem(source: "api/go.mod", message: "unreadable")])
        await store.refreshSummaries()
        XCTAssertEqual(store.scanProblems[main]?.first?.message, "unreadable")
    }

    @MainActor
    func testSettingsPersistAndReachTheEngine() throws {
        XCTAssertEqual(store.settings, h.settings.value)
        store.settings.autoFixKEV = false
        store.settings.cveList.interval = 42
        XCTAssertFalse(h.settings.value.autoFixKEV, "the engine reads the box")
        XCTAssertEqual(h.settings.value.cveList.interval, 42)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuite))
        XCTAssertEqual(SecuritySettings.load(from: defaults), store.settings)
    }

    @MainActor
    func testEngineEventsDriveThePublishedState() async {
        store.handle(.feedStatus(.kev, FeedStatus(lastError: "HTTP 503", running: false)))
        XCTAssertEqual(store.feedStatuses[.kev]?.lastError, "HTTP 503")
        store.handle(.fieldReportsInFlight(2))
        XCTAssertEqual(store.fieldReportsInFlight, 2)
        store.handle(.watchlistHit(cveID: "CVE-2026-7", terms: ["caddy"]))
        XCTAssertEqual(store.recentWatchlistHits["CVE-2026-7"], ["caddy"])
    }
}

/// The handler / Doctor hooks over the store.
final class SecurityStoreHooksTests: XCTestCase {
    var h: EngineHarness!

    override func setUpWithError() throws {
        h = EngineHarness(db: try makeDatabase())
    }

    func testFieldReportHookIsCacheFirstThenBudgeted() async throws {
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0"))
        let first = try await h.engine.fieldReport(cveID: "CVE-2026-1", refresh: false)
        XCTAssertNotNil(first)
        XCTAssertEqual(h.grok.questions.count, 1)
        _ = try await h.engine.fieldReport(cveID: "CVE-2026-1", refresh: false)
        XCTAssertEqual(h.grok.questions.count, 1, "cached")
        _ = try await h.engine.fieldReport(cveID: "CVE-2026-1", refresh: true)
        XCTAssertEqual(h.grok.questions.count, 2, "refresh runs again")
        try h.db.putFieldReport(FieldReport(cveID: "CVE-2000-1", createdAt: EngineHarness.now, costUSD: 9, text: "old"))
        do {
            _ = try await h.engine.fieldReport(cveID: "CVE-2026-1", refresh: true)
            XCTFail("over budget")
        } catch {
            XCTAssertTrue("\(error)".contains("daily field-report budget spent"), "\(error)")
        }
        do {
            _ = try await h.engine.fieldReport(cveID: "CVE-1999-1", refresh: false)
            XCTFail("unknown CVE")
        } catch {
            XCTAssertTrue("\(error)".contains("not in the local store"), "\(error)")
        }
    }

    func testCheckPackageLiveGoesThroughTheAdvisoryCache() async throws {
        let hit: [String: Any] = ["results": [["vulns": [["id": "GHSA-c76h-2ccp-4975", "modified": "2026-09-10T03:50:56.329194Z"]]]]]
        h.osvFetcher.enqueue("/v1/querybatch", json: hit)
        h.osvFetcher.enqueue("/v1/vulns/GHSA-c76h-2ccp-4975", data: try MatchingFixtures.data("GHSA-c76h-2ccp-4975.json"))
        let vulns = try await h.engine.checkPackageLive(ecosystem: .npm, name: "undici", version: "6.19.8")
        XCTAssertEqual(vulns.map(\.id), ["GHSA-c76h-2ccp-4975"])
        h.osvFetcher.enqueue("/v1/querybatch", json: hit)
        let again = try await h.engine.checkPackageLive(ecosystem: .npm, name: "undici", version: "6.19.8")
        XCTAssertEqual(again.count, 1)
        XCTAssertEqual(h.osvFetcher.calls.filter { $0.request.url!.path.hasPrefix("/v1/vulns") }.count, 1, "the second time comes from the cache")
    }

    @MainActor
    func testLockfileProblemsAndDoctorChecks() async throws {
        let p = await h.project("web", checkouts: ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [], problems: [ScanProblem(source: "api/go.mod", message: "unreadable")])
        h.inventory.set(.thisMac, [], problems: [ScanProblem(source: "docker", message: "the Docker daemon did not answer")])
        await h.engine.rescan(scope: main)
        await h.engine.rescanThisMac()
        let problems = await h.engine.lockfileProblems()
        XCTAssertEqual(problems, [
            LockfileProblem(project: "web (repo)", file: "api/go.mod", message: "unreadable"),
            LockfileProblem(project: "This Mac", file: "docker", message: "the Docker daemon did not answer"),
        ])
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SecurityStoreHooksTests-\(UUID().uuidString)"))
        let store = SecurityStore(database: h.db, engine: h.engine, settings: h.settings, projects: h.projects, defaults: defaults)
        let hooks = store.handlerHooks(callerCwd: { _ in "/repo" }, projectCheckouts: { _ in ["/repo"] })
        XCTAssertNotNil(hooks.fieldReport)
        XCTAssertNotNil(hooks.checkPackageLive)
        XCTAssertNotNil(hooks.ignore)
    }
}

private final class PhaseLog: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [ScanPhase?] = []
    var phases: [ScanPhase?] { lock.lock(); defer { lock.unlock() }; return log }
    func append(_ p: ScanPhase?) { lock.lock(); log.append(p); lock.unlock() }
}
