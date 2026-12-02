import XCTest
import SQLite3
@testable import OrchestratorSecurity

final class SecurityDatabaseTests: XCTestCase {
    // MARK: Schema

    func testFreshDatabaseWritesTheCurrentSchemaVersion() throws {
        let url = temporaryDatabaseURL()
        _ = try SecurityDatabase(at: url)
        XCTAssertEqual(try schemaVersion(at: url), SecurityDatabase.currentSchemaVersion)
    }

    func testFromFutureSchemaIsRefusedAndBackedUp() throws {
        let url = temporaryDatabaseURL()
        do { _ = try SecurityDatabase(at: url) }
        try setSchemaVersion(at: url, SecurityDatabase.currentSchemaVersion + 5)
        XCTAssertThrowsError(try SecurityDatabase(at: url)) { error in
            guard case SecurityDatabaseError.fromFutureSchema(let v, let backup) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(v, SecurityDatabase.currentSchemaVersion + 5)
            XCTAssertNotNil(backup)
            XCTAssertTrue(FileManager.default.fileExists(atPath: backup!))
        }
        // The original is untouched.
        XCTAssertEqual(try schemaVersion(at: url), SecurityDatabase.currentSchemaVersion + 5)
    }

    func testOlderSchemaIsBackedUpBeforeMigrating() throws {
        let url = temporaryDatabaseURL()
        do { _ = try SecurityDatabase(at: url) }
        try setSchemaVersion(at: url, 0)
        _ = try SecurityDatabase(at: url)
        XCTAssertEqual(try schemaVersion(at: url), SecurityDatabase.currentSchemaVersion)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        XCTAssertTrue(siblings.contains { $0.contains("backup-") && $0.contains("pre-migrate-v0") }, "\(siblings)")
    }

    /// v4 drops the duplicate affected rows older versions wrote (one copy
    /// of an advisory's entries per inventory row it hit), and
    /// `replaceAffected` never writes one again.
    func testDuplicateAffectedRowsAreDroppedAndNeverWritten() throws {
        let url = temporaryDatabaseURL()
        let record = try Fixtures.record("CVE-2026-96636")
        let row = AffectedPackage(ecosystem: .npm, package: "uuid", ranges: [VersionRangeSpec(events: [.introduced("0"), .fixed("11.1.1")])],
                                  fixedVersions: ["11.1.1"], source: .ghsa)
        do {
            let db = try SecurityDatabase(at: url)
            try db.upsert(record)
            try db.replaceAffected(cveID: record.summary.id, rows: [row, row, row])
            XCTAssertEqual(db.affected(cveIDs: [record.summary.id]).filter { $0.package.source == .ghsa }.count, 1)
        }
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let insert = "INSERT INTO affected SELECT * FROM affected WHERE source = 'ghsa';"
        XCTAssertEqual(sqlite3_exec(handle, insert + insert, nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        try setSchemaVersion(at: url, 3)
        let db = try SecurityDatabase(at: url)
        XCTAssertEqual(db.affected(cveIDs: [record.summary.id]).filter { $0.package.source == .ghsa }.count, 1)
    }

    // MARK: Records

    func testRecordRoundTrip() throws {
        let db = try makeDatabase()
        let record = try Fixtures.record("CVE-2024-4577")
        try db.upsert(record)
        let s = try XCTUnwrap(db.summary(id: "CVE-2024-4577"))
        XCTAssertEqual(s.title, record.summary.title)
        XCTAssertEqual(s.summary, record.summary.summary)
        XCTAssertEqual(s.cvssScore, record.summary.cvssScore)
        XCTAssertEqual(s.severity, .critical)
        XCTAssertEqual(s.ssvcExploitation, "active")
        XCTAssertEqual(s.references, record.summary.references)
        XCTAssertEqual(s.publishedAt?.timeIntervalSince1970 ?? 0, record.summary.publishedAt?.timeIntervalSince1970 ?? -1, accuracy: 0.001)
        XCTAssertNotNil(s.seenAt)
        XCTAssertFalse(s.isKEV)
        XCTAssertEqual(db.rawRecord(id: "CVE-2024-4577"), record.raw, "raw JSON survives zlib")
        XCTAssertEqual(db.hasFixSignal(id: "CVE-2024-4577"), true)
        XCTAssertEqual(db.recordCount(), 1)

        let rows = db.affected(cveIDs: ["CVE-2024-4577"])
        XCTAssertEqual(rows.map(\.package), record.affected)
        XCTAssertEqual(rows.first?.cveID, "CVE-2024-4577")
    }

    func testUpsertReplacesAffectedRowsPerSourceAndKeepsFeedColumns() throws {
        let db = try makeDatabase()
        var record = try Fixtures.record("CVE-2026-96636")
        try db.upsert(record)
        try db.markKEV(cveID: record.summary.id, addedAt: Date(timeIntervalSince1970: 1_700_000_000), dueAt: nil, ransomware: true)
        try db.setEPSS(cveID: record.summary.id, epss: 0.5, percentile: 0.9)
        // The matcher's OSV row sits beside the CNA's.
        try db.replaceAffected(cveID: record.summary.id, rows: [AffectedPackage(ecosystem: .pypi, package: "pillow", fixedVersions: ["13.0.0"], source: .osv)])
        XCTAssertEqual(db.affected(cveIDs: [record.summary.id]).count, 2)

        // A record update replaces the CNA rows only.
        record.affected = [AffectedPackage(vendor: "python-pillow", product: "Pillow", fixedVersions: ["13.0.1"], source: .cna)]
        record.summary.title = "updated"
        try db.upsert(record)
        let rows = db.affected(cveIDs: [record.summary.id])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.first { $0.package.source == .cna }?.package.fixedVersions, ["13.0.1"])
        XCTAssertEqual(rows.first { $0.package.source == .osv }?.package.package, "pillow")
        let s = try XCTUnwrap(db.summary(id: record.summary.id))
        XCTAssertEqual(s.title, "updated")
        XCTAssertTrue(s.isKEV)
        XCTAssertTrue(s.kevRansomware)
        XCTAssertEqual(s.epss, 0.5)
        XCTAssertEqual(db.kevCVEIDs(), [record.summary.id])
    }

    func testQueries() throws {
        let db = try makeDatabase()
        for id in ["CVE-2024-4577", "CVE-2026-96636", "CVE-2026-94140", "CVE-2026-114381"] {
            try db.upsert(try Fixtures.record(id))
        }
        try db.markKEV(cveID: "CVE-2024-4577", addedAt: Date(), dueAt: nil, ransomware: false)

        XCTAssertEqual(db.records(matching: RecordQuery(kevOnly: true)).map(\.id), ["CVE-2024-4577"])
        XCTAssertEqual(db.records(matching: RecordQuery(text: "pillow")).map(\.id), ["CVE-2026-96636"], "text search reaches affected.product")
        XCTAssertEqual(db.records(matching: RecordQuery(text: "CVE-2026-94")).map(\.id), ["CVE-2026-94140"])
        let critical = db.records(matching: RecordQuery(minimumSeverity: .critical)).map(\.id)
        XCTAssertTrue(critical.contains("CVE-2024-4577"))
        XCTAssertFalse(critical.contains("CVE-2026-94140"), "unscored records are not ≥ critical")
        let since = db.records(matching: RecordQuery(since: CVEDate.parse("2026-01-01T00:00:00Z")!)).map(\.id)
        XCTAssertFalse(since.contains("CVE-2024-4577"))
        XCTAssertEqual(since.count, 3)
        let all = db.records(matching: RecordQuery())
        XCTAssertEqual(all.count, 4)
        XCTAssertEqual(db.records(matching: RecordQuery(limit: 2, offset: 2)).map(\.id), Array(all.map(\.id)[2...]))
        XCTAssertEqual(db.summaries(ids: ["CVE-2026-96636", "nope"]).map(\.id), ["CVE-2026-96636"])

        let byName = db.affected(packageNames: ["PILLOW", "rex"])
        XCTAssertEqual(Set(byName.map(\.cveID)), ["CVE-2026-96636", "CVE-2026-94140"])
        XCTAssertEqual(db.affected(packageNames: ["rex"], ecosystem: Ecosystem("cpan")).count, 1)
        XCTAssertEqual(db.affected(packageNames: ["rex"], ecosystem: .npm).count, 0)
        XCTAssertEqual(db.affected(upsertedSince: Date().addingTimeInterval(-60)).count, db.affected(cveIDs: ["CVE-2024-4577", "CVE-2026-96636", "CVE-2026-94140", "CVE-2026-114381"]).count)
        XCTAssertEqual(db.affected(upsertedSince: Date().addingTimeInterval(60)).count, 0)
    }

    func testNVDColumns() throws {
        let db = try makeDatabase()
        try db.upsert(try Fixtures.record("CVE-2026-94140"))   // unscored
        XCTAssertNil(db.nvdCheckedAt(cveID: "CVE-2026-94140"))
        try db.setCVSS(cveID: "CVE-2026-94140", score: 7.5, vector: "CVSS:3.1/x")
        XCTAssertEqual(db.summary(id: "CVE-2026-94140")?.severity, .high)
        try db.setCVSS(cveID: "CVE-2026-94140", score: 2.0, vector: nil)
        XCTAssertEqual(db.summary(id: "CVE-2026-94140")?.cvssScore, 7.5, "onlyIfMissing keeps the first score")
        try db.markNVDChecked(cveID: "CVE-2026-94140")
        XCTAssertNotNil(db.nvdCheckedAt(cveID: "CVE-2026-94140"))
    }

    // MARK: Advisories, feed state, watchlist, alerts

    func testAdvisoryRoundTrip() throws {
        let db = try makeDatabase()
        let a = StoredAdvisory(id: "GHSA-xxxx", aliases: ["CVE-2026-1", "GO-2026-1"], modifiedAt: Date(timeIntervalSince1970: 1), summary: "s", rawJSON: Data("{\"id\":1}".utf8))
        try db.upsertAdvisory(a)
        let back = try XCTUnwrap(db.advisory(id: "GHSA-xxxx"))
        XCTAssertEqual(back.aliases, a.aliases)
        XCTAssertEqual(back.rawJSON, a.rawJSON)
        XCTAssertEqual(back.modifiedAt, a.modifiedAt)
        XCTAssertNil(db.advisory(id: "nope"))
    }

    func testFeedStateRoundTrip() throws {
        let db = try makeDatabase()
        XCTAssertNil(db.feedState(.cveList))
        let s = FeedState(source: .cveList, cursor: "2026-10-21T21:26:28.869Z", etag: "\"abc\"", lastOKAt: Date(timeIntervalSince1970: 5), lastError: nil, nextDueAt: Date(timeIntervalSince1970: 6))
        try db.putFeedState(s)
        XCTAssertEqual(db.feedState(.cveList), s)
        try db.putFeedState(FeedState(source: .cveList, cursor: "x", lastError: "boom"))
        XCTAssertEqual(db.feedState(.cveList)?.lastError, "boom")
        XCTAssertNil(db.feedState(.cveList)?.etag)
    }

    func testWatchlistAndAlerts() throws {
        let db = try makeDatabase()
        try db.addWatchlistTerm(" Caddy ")
        try db.addWatchlistTerm("macOS")
        try db.addWatchlistTerm("Caddy")
        XCTAssertEqual(db.watchlist(), ["Caddy", "macOS"])
        try db.removeWatchlistTerm("Caddy")
        XCTAssertEqual(db.watchlist(), ["macOS"])

        let project = UUID()
        XCTAssertFalse(db.alertWasSent(projectID: project, vulnID: "CVE-1", level: "critical"))
        try db.recordAlertSent(projectID: project, vulnID: "CVE-1", level: "critical")
        XCTAssertTrue(db.alertWasSent(projectID: project, vulnID: "CVE-1", level: "critical"))
        XCTAssertFalse(db.alertWasSent(projectID: project, vulnID: "CVE-1", level: "kev"))
        XCTAssertFalse(db.alertWasSent(projectID: nil, vulnID: "CVE-1", level: "critical"))
    }

    // MARK: Inventory

    func testInventoryReplacePerScopeAndSource() throws {
        let db = try makeDatabase()
        let project = UUID()
        let main = InventoryScope.checkout(projectID: project, checkoutPath: "/repo")
        let wt = InventoryScope.checkout(projectID: project, checkoutPath: "/repo-worktrees/a")
        try db.replaceInventory(scope: main, source: "pnpm-lock.yaml", items: [
            InventoryItem(scope: main, source: "pnpm-lock.yaml", ecosystem: .npm, name: "next", version: "15.0.0", direct: true),
            InventoryItem(scope: main, source: "pnpm-lock.yaml", ecosystem: .npm, name: "undici", version: "6.19.8", depPath: "next › undici"),
        ])
        try db.replaceInventory(scope: main, source: "go.mod", items: [InventoryItem(scope: main, source: "go.mod", ecosystem: .go, name: "stdlib", version: "1.22.0")])
        try db.replaceInventory(scope: wt, source: "pnpm-lock.yaml", items: [InventoryItem(scope: wt, source: "pnpm-lock.yaml", ecosystem: .npm, name: "next", version: "15.2.3")])
        try db.replaceInventory(scope: .thisMac, source: "nix profile", items: [InventoryItem(scope: .thisMac, source: "nix profile", ecosystem: .nix, name: "caddy", version: "2.8.4")])

        XCTAssertEqual(db.inventory(scope: main).count, 3)
        XCTAssertEqual(db.inventory(scope: main).first { $0.name == "undici" }?.depPath, "next › undici")
        XCTAssertEqual(db.inventory(scope: wt).map(\.version), ["15.2.3"])
        XCTAssertEqual(db.inventory(scope: .thisMac).map(\.name), ["caddy"])
        XCTAssertEqual(db.inventory(scope: .thisMac).first?.scope, .thisMac)
        XCTAssertEqual(db.allInventory().count, 5)
        XCTAssertEqual(Set(db.inventoryScopes()), [main, wt, .thisMac])

        // The lockfile shrank: its old rows go, the other source stays.
        try db.replaceInventory(scope: main, source: "pnpm-lock.yaml", items: [InventoryItem(scope: main, source: "pnpm-lock.yaml", ecosystem: .npm, name: "next", version: "15.2.3")])
        XCTAssertEqual(db.inventory(scope: main).map(\.name).sorted(), ["next", "stdlib"])
        try db.deleteInventory(scope: wt)
        XCTAssertEqual(db.inventory(scope: wt), [])
    }

    // MARK: Findings

    func testFindingReUpsertKeepsUserFields() throws {
        let db = try makeDatabase()
        let project = UUID()
        let scope = InventoryScope.checkout(projectID: project, checkoutPath: "/repo")
        let firstSeen = Date(timeIntervalSince1970: 1_700_000_000)
        let f = Finding(scope: scope, vulnID: "GHSA-1", cveID: nil, ecosystem: .npm, package: "undici", installed: "6.19.8",
                        source: "pnpm-lock.yaml", depPath: "next › undici", firstSeenAt: firstSeen, lastSeenAt: firstSeen)
        try db.upsertFinding(f)
        let session = UUID()
        try db.setFindingAgent(id: f.id, sessionID: session)
        XCTAssertEqual(db.finding(id: f.id)?.status, .fixing)
        try db.ignoreFinding(id: f.id, reason: "not reachable", reviewAt: Date(timeIntervalSince1970: 1_800_000_000))

        // The rescan sees it again, now with a fix and a CVE alias.
        let again = Finding(scope: scope, vulnID: "GHSA-1", cveID: "CVE-2026-1", ecosystem: .npm, package: "undici", installed: "6.19.8",
                            source: "pnpm-lock.yaml", direct: true, fixed: "6.21.3", fixSource: .osv, lastSeenAt: Date())
        XCTAssertEqual(again.id, f.id)
        try db.upsertFinding(again)
        let stored = try XCTUnwrap(db.finding(id: f.id))
        XCTAssertEqual(stored.status, .ignored)
        XCTAssertEqual(stored.ignoreReason, "not reachable")
        XCTAssertEqual(stored.reviewAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(stored.agentSessionID, session)
        XCTAssertEqual(stored.firstSeenAt.timeIntervalSince1970, firstSeen.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(stored.fixed, "6.21.3")
        XCTAssertEqual(stored.fixSource, .osv)
        XCTAssertEqual(stored.cveID, "CVE-2026-1")
        XCTAssertTrue(stored.direct)
        XCTAssertGreaterThan(stored.lastSeenAt, stored.firstSeenAt)
        XCTAssertEqual(stored.scope, scope)

        try db.closeFinding(id: f.id)
        let closed = try XCTUnwrap(db.finding(id: f.id))
        XCTAssertEqual(closed.status, .fixed)
        XCTAssertNotNil(closed.closedAt)
        XCTAssertNil(closed.agentSessionID)
        try db.setFindingStatus(id: f.id, status: .open)
        XCTAssertEqual(db.finding(id: f.id)?.status, .open)
    }

    func testFindingLists() throws {
        let db = try makeDatabase()
        let p1 = UUID(), p2 = UUID()
        let a = InventoryScope.checkout(projectID: p1, checkoutPath: "/a")
        let b = InventoryScope.checkout(projectID: p1, checkoutPath: "/a-worktrees/x")
        let c = InventoryScope.checkout(projectID: p2, checkoutPath: "/c")
        try db.upsertFinding(Finding(scope: a, vulnID: "CVE-1", cveID: "CVE-1", ecosystem: .npm, package: "p", installed: "1", source: "l"))
        try db.upsertFinding(Finding(scope: b, vulnID: "CVE-1", cveID: "CVE-1", ecosystem: .npm, package: "p", installed: "1", source: "l", status: .fixed))
        try db.upsertFinding(Finding(scope: c, vulnID: "CVE-2", cveID: "CVE-2", ecosystem: .go, package: "q", installed: "2", source: "go.mod"))
        try db.upsertFinding(Finding(scope: .thisMac, vulnID: "CVE-3", cveID: nil, ecosystem: .nix, package: "caddy", installed: "2.8", source: "nix profile"))
        XCTAssertEqual(db.findings(projectID: p1).count, 2)
        XCTAssertEqual(db.findings(projectID: p1, status: .open).count, 1)
        XCTAssertEqual(db.findings(scope: b).first?.status, .fixed)
        XCTAssertEqual(db.findings(scope: .thisMac).first?.package, "caddy")
        XCTAssertEqual(db.findings(status: .open).count, 3)
        XCTAssertEqual(db.findings(status: nil).count, 4)
    }

    // MARK: Field reports

    func testFieldReportRoundTripAndLedger() throws {
        let db = try makeDatabase()
        let structured = FieldReport.Structured(summary: "s", fix: .init(versions: ["1.2"], links: ["https://x"], confirmedBy: .maintainer),
                                                mitigations: ["m"], exploitation: .init(poc: true, inTheWild: .reported), disputes: [.init(claim: "c", source: "x.com/a/status/1")], xPosts: ["x.com/a/status/1"])
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        try db.putFieldReport(FieldReport(cveID: "CVE-1", createdAt: t0, costUSD: 0.23, durationMS: 42_000, xPostCount: 6, structured: structured, text: "report", grokSessionID: "g", runFolder: "/r", recordUpdatedAt: t0))
        let back = try XCTUnwrap(db.fieldReport(cveID: "CVE-1"))
        XCTAssertEqual(back.structured, structured)
        XCTAssertEqual(back.costUSD, 0.23)
        XCTAssertEqual(back.durationMS, 42_000)
        XCTAssertEqual(back.xPostCount, 6)
        XCTAssertEqual(back.text, "report")
        XCTAssertEqual(back.recordUpdatedAt, t0)
        try db.putFieldReport(FieldReport(cveID: "CVE-1", createdAt: t0.addingTimeInterval(3600), costUSD: 0.30, text: "again"))
        XCTAssertEqual(db.fieldReport(cveID: "CVE-1")?.text, "again")
        XCTAssertNil(db.fieldReport(cveID: "CVE-1")?.structured)
        XCTAssertEqual(db.fieldReportCost(since: t0.addingTimeInterval(-1)), 0.53, accuracy: 0.0001, "both runs count")
        XCTAssertEqual(db.fieldReportCost(since: t0.addingTimeInterval(1)), 0.30, accuracy: 0.0001)
    }

    // MARK: Transactions

    func testNestedTransactionRollsBackTogether() throws {
        let db = try makeDatabase()
        struct Boom: Error {}
        XCTAssertThrowsError(try db.transaction {
            try db.upsert(try Fixtures.record("CVE-2026-96636"))
            try db.putFeedState(FeedState(source: .cveList, cursor: "c"))
            throw Boom()
        })
        XCTAssertEqual(db.recordCount(), 0)
        XCTAssertNil(db.feedState(.cveList))
    }

    // MARK: Helpers

    private func schemaVersion(at url: URL) throws -> Int {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(handle, "SELECT version FROM schema_meta WHERE id = 1;", -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        return Int(sqlite3_column_int(stmt, 0))
    }

    private func setSchemaVersion(at url: URL, _ version: Int) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, "UPDATE schema_meta SET version = \(version) WHERE id = 1;", nil, nil, nil), SQLITE_OK)
    }
}
