import XCTest
@testable import OrchestratorSecurity

/// One report per project, its main branch's: read at the fetched commit,
/// rescanned only when it moves; every checkout a branch delta against it;
/// fix agents fork from main and open a pull request back.
final class SecurityEngineMainBranchTests: XCTestCase {
    var h: EngineHarness!

    override func setUpWithError() throws {
        h = EngineHarness(db: try makeDatabase())
    }

    private let mainPath = "/repo"
    private let wtPath = "/repo-worktrees/feature"

    /// A git project with `main` at `sha` on origin, its main scope's items.
    private func gitProject(sha: String = "aaa111", items: (InventoryScope) -> [InventoryItem] = { _ in [] }) async -> (SecurityProject, InventoryScope) {
        let p = await h.project(checkouts: [mainPath, wtPath], defaultBranch: "main")
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: mainPath)
        h.inventory.setHead(MainBranchHead(projectID: p.id, branch: "main", remote: "origin", sha: sha))
        h.inventory.set(main, items(main))
        h.inventory.setChanges(mainPath, [], branch: "main")
        h.inventory.setChanges(wtPath, [])
        return (p, main)
    }

    private func change(_ name: String, from: String?, to: String?, kind: DependencyChange.Kind) -> DependencyChange {
        DependencyChange(ecosystem: .npm, name: name, from: from, to: to, kind: kind, source: "pnpm-lock.yaml", direct: true, depPath: nil)
    }

    // MARK: The report

    func testTheReportIsMainsReadAtTheFetchedCommitAndRescannedOnlyWhenItMoves() async throws {
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0"))
        let (p, main) = await gitProject { [EngineHarness.npm($0, "undici", "6.19.8")] }
        await h.engine.projectsChanged()

        XCTAssertEqual(h.inventory.commitScans.map(\.1), ["aaa111"], "read from git at main's commit, not the disk")
        XCTAssertEqual(h.inventory.fetches, [p.id], "a new project is fetched first")
        XCTAssertEqual(h.db.findings(scope: main, status: .open).count, 1)
        XCTAssertEqual(h.db.mainHead(projectID: p.id)?.scannedSHA, "aaa111")
        XCTAssertEqual(h.db.mainHead(projectID: p.id)?.ref, "origin/main")
        let wtScope = InventoryScope.checkout(projectID: p.id, checkoutPath: wtPath)
        XCTAssertTrue(h.db.inventory(scope: wtScope).isEmpty, "a worktree has no report of its own")

        // Same commit: a sync fetches but doesn't rescan.
        await h.engine.syncMain(project: p, fetch: true, force: false)
        XCTAssertEqual(h.inventory.commitScans.count, 1)

        // Main moved and no longer has undici 6.19.8: rescanned, closed.
        h.inventory.setHead(MainBranchHead(projectID: p.id, branch: "main", remote: "origin", sha: "bbb222"))
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "7.0.1")])
        await h.engine.syncMain(project: p, fetch: true, force: false)
        XCTAssertEqual(h.inventory.commitScans.map(\.1), ["aaa111", "bbb222"])
        XCTAssertEqual(h.db.findings(scope: main).first?.status, .fixed)
        XCTAssertEqual(h.db.mainHead(projectID: p.id)?.scannedSHA, "bbb222")
    }

    func testAWorktreesOldReportIsPurgedNotClosed() async throws {
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0"))
        let (p, _) = await gitProject()
        // A report from before reports were main-only.
        let wt = InventoryScope.checkout(projectID: p.id, checkoutPath: wtPath)
        h.inventory.set(wt, [EngineHarness.npm(wt, "undici", "6.19.8")])
        await h.engine.rescan(scope: wt)
        XCTAssertEqual(h.db.findings(scope: wt).count, 1)

        await h.engine.projectsChanged()
        XCTAssertTrue(h.db.findings(scope: wt).isEmpty, "deleted: nothing was fixed")
        XCTAssertTrue(h.db.inventory(scope: wt).isEmpty)
        XCTAssertEqual(h.inventory.watchedCheckouts, [mainPath, wtPath], "still watched, for its delta")
    }

    func testAMovedDefaultBranchResyncsTheReport() async throws {
        let (p, _) = await gitProject()
        await h.engine.projectsChanged()
        XCTAssertEqual(h.inventory.commitScans.count, 1)
        await h.projects.set([SecurityProject(id: p.id, name: p.name, checkouts: p.checkouts, defaultBranch: "develop")])
        h.inventory.setHead(MainBranchHead(projectID: p.id, branch: "develop", remote: "origin", sha: "ddd444"))
        await h.engine.projectsChanged()
        XCTAssertEqual(h.inventory.commitScans.last?.1, "ddd444")
        XCTAssertEqual(h.db.mainHead(projectID: p.id)?.branch, "develop")
    }

    // MARK: Starred only

    func testAProjectThatIsntStarredIsScannedOnlyByHandAndNeverAlerts() async throws {
        h.settings.value.autoFixKEV = true
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0"), kev: true)
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-2", package: "lodash", introduced: "4.0.0", fixedBelow: "4.17.21", cvss: 9.1))
        let p = await h.project(checkouts: [mainPath, wtPath], defaultBranch: "main", autoScan: false)
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: mainPath)
        h.inventory.setHead(MainBranchHead(projectID: p.id, branch: "main", remote: "origin", sha: "aaa111"))
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8")])
        h.inventory.setChanges(mainPath, [], branch: "main")
        h.inventory.setChanges(wtPath, [change("undici", from: nil, to: "6.19.8", kind: .added)])

        await h.engine.projectsChanged()
        XCTAssertTrue(h.inventory.commitScans.isEmpty, "not synced on its own")
        XCTAssertTrue(h.inventory.fetches.isEmpty)
        XCTAssertTrue(h.inventory.watchedCheckouts.isEmpty, "lockfile changes are not watched")

        let summary = await h.engine.rescanProject(projectID: p.id)
        XCTAssertEqual(summary?.newFindings, 1, "Rescan by hand still scans")
        XCTAssertEqual(h.db.findings(scope: main, status: .open).count, 1)
        h.inventory.setChanges(wtPath, [change("undici", from: nil, to: "6.19.8", kind: .added),
                                        change("lodash", from: nil, to: "4.17.20", kind: .added)])
        _ = await h.engine.rescanProject(projectID: p.id)
        XCTAssertTrue(h.alerts.alerts.isEmpty, "no notifications")
        XCTAssertTrue(h.alerts.branchAlerts.isEmpty)
        XCTAssertTrue(h.launcher.launches.isEmpty, "no automatic fix agent")

        // Starred: alerts and auto-fix come back.
        await h.projects.set([SecurityProject(id: p.id, name: p.name, checkouts: p.checkouts, defaultBranch: "main", autoScan: true)])
        await h.engine.projectsChanged()
        XCTAssertEqual(h.inventory.watchedCheckouts, [mainPath, wtPath])
        _ = await h.engine.rescanProject(projectID: p.id)
        XCTAssertEqual(h.launcher.launches.count, 1)
    }

    // MARK: Branch deltas

    func testAWorktreeDeltaListsWhatItBringsInAndWhatItResolves() async throws {
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0"))
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-2", package: "lodash", introduced: "4.0.0", fixedBelow: "4.17.21", cvss: 9.1))
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-3", package: "express", introduced: "4.0.0", fixedBelow: "4.20.0", cvss: 7.5))
        let (p, main) = await gitProject { [EngineHarness.npm($0, "undici", "6.19.8")] }
        h.inventory.setChanges(wtPath, [change("lodash", from: nil, to: "4.17.20", kind: .added),
                                        change("undici", from: "6.19.8", to: "7.0.1", kind: .upgraded)])
        await h.engine.projectsChanged()

        let maybeDelta = await h.engine.checkoutDelta(path: wtPath)
        let delta = try XCTUnwrap(maybeDelta)
        XCTAssertEqual(delta.branch, "feature")
        XCTAssertEqual(delta.mainRef, "origin/main")
        XCTAssertEqual(delta.introduced.map(\.package), ["lodash"])
        XCTAssertEqual(delta.introduced.first?.cveID, "CVE-2026-2")
        XCTAssertEqual(delta.introduced.first?.fixed, "4.17.21")
        XCTAssertEqual(delta.introduced.first?.scope, .checkout(projectID: p.id, checkoutPath: wtPath))
        let mainUndici = try XCTUnwrap(h.db.findings(scope: main).first)
        XCTAssertEqual(delta.resolves, [mainUndici.id])
        XCTAssertTrue(h.db.findings(scope: .checkout(projectID: p.id, checkoutPath: wtPath)).isEmpty, "deltas are never stored")
        XCTAssertTrue(h.alerts.branchAlerts.isEmpty, "the first computation is silent")
        let mainDelta = await h.engine.checkoutDelta(path: mainPath)
        XCTAssertEqual(mainDelta?.isQuiet, true)

        // A lockfile change in the worktree: only what is new alerts.
        h.inventory.setChanges(wtPath, [change("lodash", from: nil, to: "4.17.20", kind: .added),
                                        change("express", from: nil, to: "4.19.0", kind: .added)])
        h.inventory.fire(wtPath)
        let alerted = await waitUntil { !self.h.alerts.branchAlerts.isEmpty }
        XCTAssertTrue(alerted)
        let alert = try XCTUnwrap(h.alerts.branchAlerts.first)
        XCTAssertEqual(alert.new.map(\.package), ["express"])
        XCTAssertEqual(alert.delta.checkoutPath, wtPath)
        XCTAssertTrue(alert.notify, "High")
        XCTAssertEqual(h.inventory.commitScans.count, 1, "a worktree change never rescans main")
        let after = await h.engine.checkoutDelta(path: wtPath)
        XCTAssertEqual(Set(after?.introduced.map(\.package) ?? []), ["lodash", "express"])
        XCTAssertEqual(after?.resolves, [], "the undici upgrade is gone")
    }

    func testAnUpgradeThatKeepsTheVulnerabilityResolvesNothingAndIntroducesNothing() async throws {
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0"))
        _ = await gitProject { [EngineHarness.npm($0, "undici", "6.19.8")] }
        h.inventory.setChanges(wtPath, [change("undici", from: "6.19.8", to: "6.20.0", kind: .upgraded)])
        await h.engine.projectsChanged()
        let maybeDelta = await h.engine.checkoutDelta(path: wtPath)
        let delta = try XCTUnwrap(maybeDelta)
        XCTAssertTrue(delta.introduced.isEmpty, "main already has the vulnerability")
        XCTAssertTrue(delta.resolves.isEmpty, "6.20.0 is still affected")
    }

    // MARK: Fix agents

    func testAFixAgentForksFromTheFetchedMainAndItsPullRequestHoldsNoSlot() async throws {
        h.settings.value.autoFixKEV = true
        h.settings.value.maxAutoFixPerProject = 1
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0"), kev: true)
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-2", package: "lodash", introduced: "0", fixedBelow: "4.17.21"), kev: true)
        let (p, main) = await gitProject { [EngineHarness.npm($0, "undici", "6.19.8"), EngineHarness.npm($0, "lodash", "4.17.20")] }
        await h.engine.projectsChanged()

        XCTAssertEqual(h.launcher.launches.count, 1, "one slot per project")
        let first = try XCTUnwrap(h.launcher.launches.first)
        XCTAssertEqual(first.base.ref, "origin/main")
        XCTAssertEqual(first.base.sha, "aaa111")
        XCTAssertTrue(first.brief.contains("gh pr create --base main"))
        XCTAssertTrue(first.brief.contains("cve_fix_opened"))
        XCTAssertGreaterThanOrEqual(h.inventory.fetches.count, 2, "fetched again right before the launch")

        // The agent opened its pull request: the slot frees, the other KEV starts, the first never restarts.
        let url = "https://github.com/acme/app/pull/7"
        let linked = try await h.engine.recordFixPR(findingID: first.finding.id, url: url)
        XCTAssertEqual(linked.status, .fixing)
        XCTAssertEqual(linked.prURL, url)
        await h.engine.pumpAutoFix()
        XCTAssertEqual(h.launcher.launches.count, 2)
        XCTAssertNotEqual(h.launcher.launches[1].finding.id, first.finding.id)

        // Closed unmerged: back to open, no automatic retry this run.
        h.pullRequests.set(url, .closed)
        await h.engine.checkPullRequests(projectID: p.id)
        let reopened = try XCTUnwrap(h.db.finding(id: first.finding.id))
        XCTAssertEqual(reopened.status, .open)
        XCTAssertNil(reopened.prURL)
        XCTAssertEqual(h.launcher.launches.count, 2)

        // Merged: main moves past the version and the scan closes it.
        _ = try await h.engine.recordFixPR(findingID: first.finding.id, url: url)
        h.pullRequests.set(url, .merged)
        h.inventory.setHead(MainBranchHead(projectID: p.id, branch: "main", remote: "origin", sha: "ccc333"))
        // Both KEVs share a first-seen time, so either may have gone first.
        let fixedFirst = first.finding.package == "undici"
        h.inventory.set(main, [EngineHarness.npm(main, "undici", fixedFirst ? "7.0.1" : "6.19.8"),
                               EngineHarness.npm(main, "lodash", fixedFirst ? "4.17.20" : "4.17.21")])
        await h.engine.syncMain(project: p, fetch: true, force: false)
        let closed = try XCTUnwrap(h.db.finding(id: first.finding.id))
        XCTAssertEqual(closed.status, .fixed)
        XCTAssertEqual(closed.prURL, url, "the link stays on the closed finding")
    }

    // MARK: Rescan

    func testRescanProjectFetchesRescansAndSummarizes() async throws {
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0"))
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-2", package: "lodash", introduced: "0", fixedBelow: "4.17.21"))
        let (p, main) = await gitProject { [EngineHarness.npm($0, "undici", "6.19.8")] }
        await h.engine.projectsChanged()

        let maybeSame = await h.engine.rescanProject(projectID: p.id)
        let same = try XCTUnwrap(maybeSame)
        XCTAssertEqual(h.inventory.commitScans.count, 2, "Rescan reads main again even when it didn't move")
        XCTAssertEqual(same.ref, "origin/main")
        XCTAssertEqual(same.shortSHA, "aaa111")
        XCTAssertFalse(same.commitChanged)
        XCTAssertEqual(same.newFindings, 0)
        XCTAssertEqual(same.closedFindings, 0)
        XCTAssertEqual(same.open, 1)
        XCTAssertEqual(same.packages, 1)

        h.inventory.setHead(MainBranchHead(projectID: p.id, branch: "main", remote: "origin", sha: "bbb2220000"))
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "7.0.1"), EngineHarness.npm(main, "lodash", "4.17.20")])
        let maybeMoved = await h.engine.rescanProject(projectID: p.id)
        let moved = try XCTUnwrap(maybeMoved)
        XCTAssertTrue(moved.commitChanged)
        XCTAssertEqual(moved.shortSHA, "bbb2220")
        XCTAssertEqual(moved.newFindings, 1)
        XCTAssertEqual(moved.closedFindings, 1)
    }

    @MainActor
    func testStoreRescanStaysBusyForTheMinimumTime() async throws {
        let (p, _) = await gitProject()
        let store = SecurityStore(database: h.db, engine: h.engine, settings: h.settings, projects: h.projects,
                                  defaults: UserDefaults(suiteName: "security-test-\(UUID().uuidString)")!)
        await h.engine.projectsChanged()
        let started = Date()
        let summary = await store.rescanProject(projectID: p.id)
        XCTAssertNotNil(summary)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), SecurityStore.minimumRescanShown - 0.05)
        XCTAssertTrue(store.rescanning.isEmpty)
    }
}
