import XCTest
@testable import OrchestratorSecurity

/// The pipeline end to end over fakes: feeds → matcher → findings →
/// alerts / auto-fix / field reports, and closing on rescan.
final class SecurityEngineTests: XCTestCase {
    var h: EngineHarness!

    override func setUpWithError() throws {
        h = EngineHarness(db: try makeDatabase())
    }

    // MARK: Fast path

    func testNewCVEListRecordHitsAPnpmItemViaTheFastPath() async throws {
        let p = await h.project(checkouts: ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8"), EngineHarness.npm(main, "express", "4.19.0")])
        await h.engine.rescan(scope: main)
        XCTAssertEqual(h.db.inventory(scope: main).count, 2)
        XCTAssertTrue(h.db.findings(scope: main).isEmpty, "nothing in the store yet")

        h.serveCVEList(["CVE-2026-114381": EngineHarness.npmRecord(id: "CVE-2026-114381", package: "undici", introduced: "6.0.0", fixedBelow: "6.21.1")])
        let result = await h.engine.cveListPass()
        XCTAssertNil(result.error)
        XCTAssertEqual(result.changedIDs, ["CVE-2026-114381"])

        let findings = h.db.findings(scope: main)
        XCTAssertEqual(findings.count, 1)
        let f = try XCTUnwrap(findings.first)
        XCTAssertEqual(f.vulnID, "CVE-2026-114381")
        XCTAssertEqual(f.package, "undici")
        XCTAssertEqual(f.fixed, "6.21.1")
        XCTAssertEqual(f.fixSource, .cnaRange)
        XCTAssertEqual(f.status, .open)
        XCTAssertFalse(f.possible)
        XCTAssertEqual(f.source, "pnpm-lock.yaml")

        // Unscored counts as High: one Mac notification, no phone alarm.
        XCTAssertEqual(h.alerts.alerts.count, 1)
        XCTAssertEqual(h.alerts.alerts.first?.level, .notification)
        XCTAssertEqual(h.alerts.alerts.first?.project?.id, p.id)
        XCTAssertFalse(h.alerts.alerts.first!.autoFixStarted)
        XCTAssertTrue(h.db.alertWasSent(projectID: p.id, vulnID: "CVE-2026-114381", level: "notification"))

        // The same record again (304): nothing new, no second alert.
        _ = await h.engine.cveListPass()
        XCTAssertEqual(h.alerts.alerts.count, 1)
        XCTAssertEqual(h.db.findings(scope: main).count, 1)

        // Feed state carries the next due time from Settings, not the feed's constant.
        let state = try XCTUnwrap(h.db.feedState(.cveList))
        XCTAssertEqual(state.nextDueAt, EngineHarness.now.addingTimeInterval(h.settings.value.cveList.interval))
        XCTAssertNil(state.lastError)
        let status = await h.engine.feedStatus(.cveList)
        XCTAssertFalse(status.running)
    }

    func testFastPathAlsoRunsForRowsThatAppearAfterTheRecord() async throws {
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "6.0.0", fixedBelow: "6.21.1", cvss: 9.8))
        let p = await h.project(checkouts: ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8")])
        await h.engine.rescan(scope: main)
        let f = try XCTUnwrap(h.db.findings(scope: main).first)
        XCTAssertEqual(f.cveID, "CVE-2026-1")
        XCTAssertEqual(f.fixed, "6.21.1")
        XCTAssertEqual(h.alerts.alerts.map(\.level), [.notification], "Critical, not KEV: a notification")
        // The scan report is stored for the panel and the Doctor.
        XCTAssertEqual(h.db.scannedSources(scope: main), [ScannedSource(source: "pnpm-lock.yaml", kind: "npm", count: 1)])
        XCTAssertEqual(h.db.lastScannedAt(scope: main), EngineHarness.now)
    }

    // MARK: OSV path

    func testOSVPathOnInventoryChangeCachesAdvisoriesAndStoresAffected() async throws {
        h.settings.value.osv.enabled = true
        let p = await h.project(checkouts: ["/repo", "/repo-worktrees/wt"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        let wt = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo-worktrees/wt")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8")])
        let hit: [String: Any] = ["results": [["vulns": [["id": "GHSA-c76h-2ccp-4975", "modified": "2026-09-10T03:50:56.329194Z"]]]]]
        h.osvFetcher.enqueue("/v1/querybatch", json: hit)
        h.osvFetcher.enqueue("/v1/vulns/GHSA-c76h-2ccp-4975", data: try MatchingFixtures.data("GHSA-c76h-2ccp-4975.json"))

        await h.engine.rescan(scope: main)
        let f = try XCTUnwrap(h.db.findings(scope: main).first)
        XCTAssertEqual(f.vulnID, "GHSA-c76h-2ccp-4975")
        XCTAssertEqual(f.cveID, "CVE-2025-22150")
        XCTAssertEqual(f.fixed, "6.21.1")
        XCTAssertEqual(f.fixSource, .ghsa)
        XCTAssertEqual(h.osvFetcher.calls.map { $0.request.url!.path }, ["/v1/querybatch", "/v1/vulns/GHSA-c76h-2ccp-4975"])
        // The advisory is cached, the CVE has a (stub) record and OSV's affected rows.
        XCTAssertNotNil(h.db.advisory(id: "GHSA-c76h-2ccp-4975"))
        let cve = try XCTUnwrap(h.db.summary(id: "CVE-2025-22150"))
        XCTAssertEqual(cve.severity, .medium, "the stub carries OSV's score")
        XCTAssertEqual(h.db.affected(cveIDs: ["CVE-2025-22150"]).map(\.package.source), [.ghsa, .ghsa, .ghsa])
        XCTAssertNil(h.db.feedState(.osv)?.lastError)

        // An unchanged inventory asks OSV nothing.
        await h.engine.rescan(scope: main)
        XCTAssertEqual(h.osvFetcher.calls.count, 2)

        // The same row in a worktree: querybatch again, the vuln from the cache.
        h.inventory.set(wt, [EngineHarness.npm(wt, "undici", "6.19.8")])
        h.osvFetcher.enqueue("/v1/querybatch", json: hit)
        await h.engine.rescan(scope: wt)
        XCTAssertEqual(h.osvFetcher.calls.count, 3)
        XCTAssertEqual(h.db.findings(scope: wt).count, 1)
        XCTAssertEqual(h.db.findings(scope: main).count, 1, "per checkout")
        XCTAssertTrue(h.alerts.alerts.isEmpty, "Medium (CVSS 6.8): a badge, no notification")
        XCTAssertEqual(h.db.findings(status: .open).count, 2)
    }

    func testOSVWinsOverTheCNAFindingForTheSameCVE() async throws {
        h.settings.value.osv.enabled = true
        // The CVE List already delivered CVE-2025-22150 with a CNA range.
        try h.store(EngineHarness.npmRecord(id: "CVE-2025-22150", package: "undici", introduced: "6.0.0", fixedBelow: "6.21.2"))
        let p = await h.project(checkouts: ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8")])
        h.osvFetcher.enqueue("/v1/querybatch", json: ["results": [["vulns": [["id": "GHSA-c76h-2ccp-4975", "modified": "2026-09-10T03:50:56.329194Z"]]]]])
        h.osvFetcher.enqueue("/v1/vulns/GHSA-c76h-2ccp-4975", data: try MatchingFixtures.data("GHSA-c76h-2ccp-4975.json"))
        await h.engine.rescan(scope: main)
        let findings = h.db.findings(scope: main)
        XCTAssertEqual(findings.map(\.vulnID), ["GHSA-c76h-2ccp-4975"], "the CNA finding for the same CVE is dropped")
        XCTAssertEqual(findings.first?.fixed, "6.21.1")
    }

    // MARK: Closing

    func testRescanWithoutTheVersionClosesTheFindingAndFreesTheAgent() async throws {
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "6.0.0", fixedBelow: "6.21.1"))
        let p = await h.project(checkouts: ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8"), EngineHarness.npm(main, "express", "4.19.0")])
        await h.engine.rescan(scope: main)
        let id = try XCTUnwrap(h.db.findings(scope: main).first?.id)
        let session = try await h.engine.startFix(findingID: id)
        XCTAssertEqual(h.db.finding(id: id)?.status, .fixing)
        XCTAssertEqual(h.db.finding(id: id)?.agentSessionID, session)
        XCTAssertEqual(h.launcher.launches.first?.mode, .fix)

        // The agent bumped undici: a rescan no longer has 6.19.8.
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.21.1"), EngineHarness.npm(main, "express", "4.19.0")])
        await h.engine.rescan(scope: main)
        let closed = try XCTUnwrap(h.db.finding(id: id))
        XCTAssertEqual(closed.status, .fixed)
        XCTAssertEqual(closed.closedAt, EngineHarness.now)
        XCTAssertNil(closed.agentSessionID)
        XCTAssertEqual(h.db.inventory(scope: main).map(\.version).sorted(), ["4.19.0", "6.21.1"])
    }

    // MARK: Mitigated

    /// `cve_mitigate` writes the checkout's file and the rescan flips the
    /// finding; the file alone (another checkout, a merge) does the same;
    /// a version move reopens; the version leaving closes.
    func testMitigationFileDrivesTheMitigatedStatusAcrossRescans() async throws {
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "6.0.0", fixedBelow: nil, affectedVersions: ["6.19.8", "6.19.9"]))
        let checkout = FileManager.default.temporaryDirectory.appendingPathComponent("engine-mitigate-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: checkout, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: checkout) }
        let p = await h.project(checkouts: [checkout])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: checkout)
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8")])
        await h.engine.rescan(scope: main)
        let id = try XCTUnwrap(h.db.findings(scope: main).first?.id)
        _ = try await h.engine.startMitigate(findingID: id)
        XCTAssertEqual(h.db.finding(id: id)?.status, .fixing)
        XCTAssertTrue(h.launcher.launches.first!.brief.contains("cve_mitigate"), "the brief ends with the tool call")
        XCTAssertTrue(h.launcher.launches.first!.brief.contains("Finding id: `\(id)`"))

        // The agent recorded its mitigation.
        let file = try await h.engine.mitigate(findingID: id, note: "boundary generation replaced in src/upload.ts", checkout: checkout)
        XCTAssertEqual(file, checkout + "/.orchestrator/security-mitigations.json")
        var f = try XCTUnwrap(h.db.finding(id: id))
        XCTAssertEqual(f.status, .mitigated)
        XCTAssertEqual(f.mitigation, "boundary generation replaced in src/upload.ts")
        XCTAssertNil(f.agentSessionID)
        XCTAssertEqual(h.db.findings(status: .mitigated).count, 1)
        XCTAssertEqual(h.db.findings(status: .open).count, 0)

        // Rescans keep it mitigated while the version and the entry stay.
        await h.engine.rescan(scope: main)
        XCTAssertEqual(h.db.finding(id: id)?.status, .mitigated)

        // Un-ignoring is not involved; the note changes in the file → note follows.
        var entries = try MitigationsFile.read(checkoutPath: checkout)
        entries[0].note = "moved to src/net/upload.ts"
        try MitigationsFile.encode(entries).write(to: MitigationsFile.url(checkoutPath: checkout))
        await h.engine.rescan(scope: main)
        XCTAssertEqual(h.db.finding(id: id)?.mitigation, "moved to src/net/upload.ts")

        // The installed version moved to another vulnerable one: the old row
        // closes (6.19.8 left) and the new row is open, because the entry
        // was judged for 6.19.8, not 6.19.9.
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.9")])
        await h.engine.rescan(scope: main)
        XCTAssertEqual(h.db.finding(id: id)?.status, .fixed, "6.19.8 left")
        let moved = try XCTUnwrap(h.db.findings(scope: main).first { $0.installed == "6.19.9" })
        XCTAssertEqual(moved.status, .open)
        XCTAssertNil(moved.mitigation)

        // An entry for the new version (the agent re-judged it) → mitigated;
        // the file emptied (merge dropped it) → open again.
        _ = try await h.engine.mitigate(findingID: moved.id, note: "still guarded", checkout: checkout)
        XCTAssertEqual(h.db.finding(id: moved.id)?.status, .mitigated)
        try MitigationsFile.encode([]).write(to: MitigationsFile.url(checkoutPath: checkout))
        await h.engine.rescan(scope: main)
        f = try XCTUnwrap(h.db.finding(id: moved.id))
        XCTAssertEqual(f.status, .open)
        XCTAssertNil(f.mitigation)
    }

    // MARK: KEV

    func testKEVAddedPagesOnceThenEscalatesAndStartsAnAgent() async throws {
        h.settings.value.autoFixKEV = true
        let p = await h.project(checkouts: ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8")])
        await h.engine.rescan(scope: main)
        h.serveCVEList(["CVE-2026-114381": EngineHarness.npmRecord(id: "CVE-2026-114381", package: "undici", introduced: "6.0.0", fixedBelow: "6.21.1", cvss: 7.5)])
        _ = await h.engine.cveListPass()
        XCTAssertEqual(h.alerts.alerts.map(\.level), [.notification])
        XCTAssertTrue(h.launcher.launches.isEmpty, "High, not KEV: no automatic agent")

        h.serveKEV(["CVE-2026-114381"])
        let kev = await h.engine.kevPass()
        XCTAssertEqual(kev.added, ["CVE-2026-114381"])
        XCTAssertEqual(h.alerts.alerts.map(\.level), [.notification, .phone], "escalation: the phone alarm after the notification")
        let phone = try XCTUnwrap(h.alerts.alerts(level: .phone).first)
        XCTAssertTrue(phone.autoFixStarted, "the alarm says an agent was started")
        XCTAssertEqual(h.launcher.launches.count, 1)
        XCTAssertEqual(phone.autoFixSession, h.launcher.launches.first?.session)
        XCTAssertEqual(h.db.findings(scope: main).first?.status, .fixing)
        XCTAssertEqual(phone.cve?.isKEV, true)

        // Another KEV pass (same catalogue) and another feed pass: nothing repeats.
        _ = await h.engine.kevPass()
        h.serveCVEList(["CVE-2026-114381": EngineHarness.npmRecord(id: "CVE-2026-114381", package: "undici", introduced: "6.0.0", fixedBelow: "6.21.1", cvss: 7.5, updated: "2026-10-22T01:00:00.000Z")],
                       fetchTime: "2026-10-22T01:30:00.000Z", etag: "\"log-2\"")
        _ = await h.engine.cveListPass()
        XCTAssertEqual(h.alerts.alerts.count, 2)
        XCTAssertEqual(h.launcher.launches.count, 1)
    }

    func testPossibleMatchesAndThisMacNeverPageOrAutoFix() async throws {
        h.settings.value.autoFixKEV = true
        // Name only (explicit versions that don't include ours): nothing. A
        // KEV record with no usable range: a possible finding, badge at most.
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-2", package: "undici", fixedBelow: nil, affectedVersions: [], cvss: 9.8), kev: true)
        let p = await h.project(checkouts: ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8")])
        // An npm-registry record never names a Nix build; a vendor + product one does.
        try h.store(EngineHarness.productRecord(id: "CVE-2026-9", vendor: "haxx", product: "curl", affectedVersions: ["8.0.0"], cvss: 9.8), kev: true)
        h.inventory.set(.thisMac, [InventoryItem(scope: .thisMac, source: "nix profile", ecosystem: .nix, name: "undici", version: "6.19.8"),
                                   InventoryItem(scope: .thisMac, source: "nix profile", ecosystem: .nix, name: "curl", version: "8.0.0")])
        await h.engine.rescan(scope: main)
        await h.engine.rescanThisMac()
        let f = try XCTUnwrap(h.db.findings(scope: main).first)
        XCTAssertTrue(f.possible)
        XCTAssertTrue(h.alerts.alerts.isEmpty)
        XCTAssertTrue(h.launcher.launches.isEmpty)
        XCTAssertEqual(h.db.findings(scope: .thisMac).map(\.package), ["curl"], "Nix undici is not npm's undici")
        let mac = try XCTUnwrap(h.db.findings(scope: .thisMac).first, "the Nix row matches by vendor + product")
        XCTAssertEqual(mac.scope, .thisMac)
        do {
            _ = try await h.engine.startFix(findingID: mac.id)
            XCTFail("Fix with agent is not offered for This Mac")
        } catch {
            XCTAssertEqual(error as? SecurityEngineError, .notFixable("Fix with agent is not offered for This Mac"))
        }
    }

    // MARK: Auto-fix

    func testAutoFixCapsPerProjectAndInAllAndTheQueueDrainsAsAgentsFinish() async throws {
        h.settings.value.autoFixKEV = true
        for n in 1...6 {
            try h.store(EngineHarness.npmRecord(id: "CVE-2026-\(n)", package: "pkg\(n)", introduced: "0", fixedBelow: "2.0.0", cvss: 7.5), kev: true)
        }
        let a = await h.project("a", checkouts: ["/a", "/a-worktrees/x"])
        let b = await h.project("b", checkouts: ["/b"])
        let aMain = InventoryScope.checkout(projectID: a.id, checkoutPath: "/a")
        let aWT = InventoryScope.checkout(projectID: a.id, checkoutPath: "/a-worktrees/x")
        let bMain = InventoryScope.checkout(projectID: b.id, checkoutPath: "/b")
        h.inventory.set(aMain, (1...3).map { EngineHarness.npm(aMain, "pkg\($0)", "1.0.0") })
        h.inventory.set(aWT, (1...3).map { EngineHarness.npm(aWT, "pkg\($0)", "1.0.0") })
        h.inventory.set(bMain, (4...6).map { EngineHarness.npm(bMain, "pkg\($0)", "1.0.0") })

        await h.engine.rescan(scope: aWT)
        XCTAssertEqual(h.launcher.launches(project: a.id).count, 2, "two per project")
        await h.engine.rescan(scope: aMain)
        XCTAssertEqual(h.launcher.launches(project: a.id).count, 2, "main's copies of the same vulns don't start more")
        XCTAssertEqual(Set(h.launcher.launches(project: a.id).map(\.finding.scope)), [aWT], "the worktree had them first; main wasn't scanned yet")
        await h.engine.rescan(scope: bMain)
        XCTAssertEqual(h.launcher.launches(project: b.id).count, 2)
        XCTAssertEqual(h.launcher.launches.count, 4, "four in all")
        XCTAssertEqual(h.db.findings(status: .fixing).count, 4)
        XCTAssertEqual(h.alerts.alerts(level: .phone).count, 6, "every KEV vuln pages, started or queued")
        XCTAssertEqual(h.alerts.alerts(level: .phone).filter(\.autoFixStarted).count, 4)

        // One of a's agents finishes: its worktree no longer has pkg1.
        let done = h.launcher.launches(project: a.id)[0].finding
        h.inventory.set(aWT, (1...3).filter { "pkg\($0)" != done.package }.map { EngineHarness.npm(aWT, "pkg\($0)", "1.0.0") })
        await h.engine.rescan(scope: aWT)
        XCTAssertEqual(h.db.finding(id: done.id)?.status, .fixed)
        XCTAssertEqual(h.launcher.launches.count, 5, "the queued one starts as a slot frees")
        let fifth = h.launcher.launches[4]
        XCTAssertEqual(fifth.finding.scope.projectID, a.id)
        XCTAssertEqual(fifth.finding.scope, aMain, "main has it now, so the agent works in main")
        XCTAssertEqual(h.db.findings(status: .fixing).count, 4)

        // Manual starts ignore the caps.
        let queued = try XCTUnwrap(h.db.findings(status: .open).first { $0.scope.projectID == b.id })
        _ = try await h.engine.startFix(findingID: queued.id)
        XCTAssertEqual(h.db.findings(status: .fixing).count, 5)
    }

    func testNoFixKEVFindingGetsMitigateMode() async throws {
        h.settings.value.autoFixKEV = true
        // Explicit affected versions, no fixed version anywhere.
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-9", package: "undici", fixedBelow: nil, affectedVersions: ["6.19.8"], cvss: 9.1), kev: true)
        let p = await h.project(checkouts: ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8")])
        await h.engine.rescan(scope: main)
        let f = try XCTUnwrap(h.db.findings(scope: main).first)
        XCTAssertTrue(f.noFix)
        XCTAssertFalse(f.possible)
        let launch = try XCTUnwrap(h.launcher.launches.first)
        XCTAssertEqual(launch.mode, .mitigate)
        XCTAssertEqual(h.db.finding(id: f.id)?.status, .fixing)
    }

    func testClearAgentReopensWithoutAnotherAutomaticAttempt() async throws {
        h.settings.value.autoFixKEV = true
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0"), kev: true)
        let p = await h.project(checkouts: ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8")])
        await h.engine.rescan(scope: main)
        let id = try XCTUnwrap(h.db.findings(scope: main).first?.id)
        XCTAssertEqual(h.launcher.launches.count, 1)
        await h.engine.clearAgent(findingID: id)
        XCTAssertEqual(h.db.finding(id: id)?.status, .open)
        await h.engine.rescan(scope: main)
        XCTAssertEqual(h.launcher.launches.count, 1, "no loop: one automatic attempt per (project, vuln)")
    }

    // MARK: Field reports

    func testAutomaticFieldReportsRunForKEVAndStopAtTheBudget() async throws {
        h.settings.value.fieldReportsAuto = true
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0"), kev: true)
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-2", package: "express", introduced: "0", fixedBelow: "5.0.0", cvss: 5.0))
        let p = await h.project(checkouts: ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8"), EngineHarness.npm(main, "express", "4.19.0")])
        await h.engine.rescan(scope: main)
        let reported = await waitUntil { self.h.db.fieldReport(cveID: "CVE-2026-1") != nil }
        XCTAssertTrue(reported, "the KEV CVE gets a report by itself")
        XCTAssertNil(h.db.fieldReport(cveID: "CVE-2026-2"), "Medium with a fix: not eligible")
        let report = try XCTUnwrap(h.db.fieldReport(cveID: "CVE-2026-1"))
        XCTAssertEqual(report.structured?.fix.versions, ["6.21.1"])
        XCTAssertEqual(report.costUSD, 0.2)
        XCTAssertEqual(h.grok.questions.count, 1)
        XCTAssertTrue(h.grok.questions[0].contains("CVE-2026-1 (undici bug; affected: undici (npm) < 7.0.0"))
        let drained = await waitUntil { await self.h.engine.fieldReportsInFlightCount == 0 }
        XCTAssertTrue(drained)

        // Today's ledger is nearly spent: the next eligible CVE waits.
        try h.db.putFieldReport(FieldReport(cveID: "CVE-2000-1", createdAt: EngineHarness.now, costUSD: 4.7, text: "old"))
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-3", package: "lodash", introduced: "0", fixedBelow: "5.0.0"), kev: true)
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8"), EngineHarness.npm(main, "express", "4.19.0"), EngineHarness.npm(main, "lodash", "4.17.0")])
        await h.engine.rescan(scope: main)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(h.db.fieldReport(cveID: "CVE-2026-3"))
        XCTAssertEqual(h.grok.questions.count, 1)
        let budget = await h.engine.fieldReportBudget()
        XCTAssertEqual(budget.spentTodayUSD, 4.9, accuracy: 0.001)
        XCTAssertFalse(budget.allowsRun)

        // On demand: asks first, then runs when forced.
        guard case .overBudget = await h.engine.requestFieldReport(cveID: "CVE-2026-3", force: false) else { return XCTFail("expected overBudget") }
        guard case .ran(let forced) = await h.engine.requestFieldReport(cveID: "CVE-2026-3", force: true) else { return XCTFail("expected ran") }
        XCTAssertEqual(forced.cveID, "CVE-2026-3")
        XCTAssertNotNil(h.db.fieldReport(cveID: "CVE-2026-3"))
        XCTAssertEqual(h.grok.questions.count, 2)
    }

    // MARK: Projects

    func testARemovedProjectIsRetiredAndItsFindingsClose() async throws {
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0"))
        let p = await h.project(checkouts: ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8")])
        await h.engine.projectsChanged()
        XCTAssertEqual(h.db.findings(scope: main, status: .open).count, 1)

        await h.projects.set([])
        await h.engine.projectsChanged()
        XCTAssertTrue(h.db.inventory(scope: main).isEmpty)
        XCTAssertEqual(h.db.findings(scope: main).first?.status, .fixed)
    }

    func testWithoutGitTheWatcherRescansTheMainCheckout() async throws {
        try h.store(EngineHarness.npmRecord(id: "CVE-2026-1", package: "undici", introduced: "0", fixedBelow: "7.0.0"))
        let p = await h.project(checkouts: ["/repo"])
        await h.engine.projectsChanged()
        XCTAssertEqual(h.inventory.watchedCheckouts, ["/repo"])
        let main = InventoryScope.checkout(projectID: p.id, checkoutPath: "/repo")
        h.inventory.set(main, [EngineHarness.npm(main, "undici", "6.19.8")])
        h.inventory.fire("/repo")
        let rescanned = await waitUntil { self.h.db.findings(scope: main, status: .open).count == 1 }
        XCTAssertTrue(rescanned)
    }
}
