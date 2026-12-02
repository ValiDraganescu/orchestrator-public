import XCTest
import OrchestratorCore
@testable import OrchestratorSecurity

/// Spec §13 over a temp database: every check is a pure read of the feed
/// state, today's spend, an injected lockfile-problem list and a fake
/// grok path. Nothing here touches the machine or the network.
final class SecurityDoctorChecksTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func run(_ id: String, db: SecurityDatabase?, problems: [LockfileProblem] = [], budget: Double = 5,
                     grok: String? = "/Users/me/.grok/bin/grok", at: Date? = nil) async -> DoctorCheckResult {
        let t = at ?? now
        let checks = SecurityDoctorChecks.all(database: { db }, lockfileProblems: { problems }, dailyBudgetUSD: { budget },
                                              grokBinary: { grok }, now: { t })
        return await checks.first { $0.id == id }!.run()
    }

    // MARK: CVE List

    func testCVEFeedNeverSyncedNeedsAttention() async throws {
        let r = await run("security.cve-feed", db: try makeDatabase())
        XCTAssertEqual(r.status, .attention)
        XCTAssertEqual(r.detail, "never synced")
        XCTAssertEqual(r.fix, "Settings → Security")
    }

    func testCVEFeedStaleOnlyPastTheGrace() async throws {
        let db = try makeDatabase()
        try db.putFeedState(FeedState(source: .cveList, lastOKAt: now.addingTimeInterval(-20 * 60), nextDueAt: now.addingTimeInterval(-29 * 60)))
        let fresh = await run("security.cve-feed", db: db)
        XCTAssertEqual(fresh.status, .ok)
        XCTAssertEqual(fresh.detail, "last ok 20 min ago · 0 records")
        try db.putFeedState(FeedState(source: .cveList, lastOKAt: now.addingTimeInterval(-3 * 3600), lastError: "HTTP 503", nextDueAt: now.addingTimeInterval(-31 * 60)))
        let stale = await run("security.cve-feed", db: db)
        XCTAssertEqual(stale.status, .attention)
        XCTAssertEqual(stale.detail, "stale: 31 min past due (last ok 3 h ago) · last error: HTTP 503")
    }

    // MARK: KEV

    func testKEVStaleAfter26Hours() async throws {
        let db = try makeDatabase()
        try db.putFeedState(FeedState(source: .kev, lastOKAt: now.addingTimeInterval(-25 * 3600)))
        let ok = await run("security.kev-feed", db: db)
        XCTAssertEqual(ok.status, .ok)
        XCTAssertEqual(ok.detail, "last ok 25 h ago · 0 known exploited")
        try db.putFeedState(FeedState(source: .kev, lastOKAt: now.addingTimeInterval(-27 * 3600), lastError: "timeout"))
        let stale = await run("security.kev-feed", db: db)
        XCTAssertEqual(stale.status, .attention)
        XCTAssertEqual(stale.detail, "stale: last ok 27 h ago · last error: timeout")
        let never = await run("security.kev-feed", db: try makeDatabase())
        XCTAssertEqual(never.status, .attention)
        XCTAssertEqual(never.detail, "never synced")
    }

    // MARK: OSV

    func testOSVUnreachableUntilALaterSuccess() async throws {
        let db = try makeDatabase()
        let unasked = await run("security.osv", db: db)
        XCTAssertEqual(unasked.status, .ok, "never asked is not a problem")
        try db.putFeedState(FeedState(source: .osv, lastOKAt: now.addingTimeInterval(-7200), lastError: "connection refused", nextDueAt: now.addingTimeInterval(-60)))
        let down = await run("security.osv", db: db)
        XCTAssertEqual(down.status, .attention)
        XCTAssertEqual(down.detail, "unreachable: connection refused · last ok 2 h ago")
        XCTAssertEqual(down.fix, "https://status.osv.dev")
        try db.putFeedState(FeedState(source: .osv, lastOKAt: now.addingTimeInterval(-30), lastError: nil))
        let back = await run("security.osv", db: db)
        XCTAssertEqual(back.status, .ok)
        XCTAssertEqual(back.detail, "last ok 30 s ago")
    }

    // MARK: Lockfiles

    func testLockfileProblemsComeFromTheProvider() async throws {
        let db = try makeDatabase()
        let clean = await run("security.lockfiles", db: db)
        XCTAssertEqual(clean.detail, "every lockfile parsed")
        let r = await run("security.lockfiles", db: db, problems: [
            LockfileProblem(project: "app", file: "web/pnpm-lock.yaml", message: "unsupported lockfileVersion 10"),
            LockfileProblem(project: "api", file: "go.mod", message: "parse error line 3"),
        ])
        XCTAssertEqual(r.status, .attention)
        XCTAssertEqual(r.detail, "2 lockfiles could not be read: app: web/pnpm-lock.yaml (unsupported lockfileVersion 10); api: go.mod (parse error line 3)")
    }

    // MARK: Field reports

    func testGrokMissingTurnsFieldReportsOff() async throws {
        let db = try makeDatabase()
        let off = await run("security.grok", db: db, grok: nil)
        XCTAssertEqual(off.status, .off)
        XCTAssertTrue(off.detail.hasPrefix("grok not installed · field reports off"))
        XCTAssertEqual(off.fix, "https://docs.x.ai/docs/grok-build")
        let on = await run("security.grok", db: db, grok: NSHomeDirectory() + "/.grok/bin/grok")
        XCTAssertEqual(on.status, .ok)
        XCTAssertEqual(on.detail, "field reports on · ~/.grok/bin/grok")
    }

    func testBudgetHitWhenAnotherRunWouldNotFit() async throws {
        let db = try makeDatabase()
        let today = Calendar.current.startOfDay(for: Date()).addingTimeInterval(60)
        for i in 0..<3 {
            try db.putFieldReport(FieldReport(cveID: "CVE-2026-\(1000 + i)", createdAt: today, costUSD: 1.6, text: "…"))
        }
        let ok = await run("security.field-report-budget", db: db, budget: 5.1, at: Date())
        XCTAssertEqual(ok.status, .ok)
        XCTAssertEqual(ok.detail, "$4.80 of $5.10 spent today")
        let hit = await run("security.field-report-budget", db: db, budget: 5, at: Date())
        XCTAssertEqual(hit.status, .attention)
        XCTAssertEqual(hit.detail, "daily budget hit: $4.80 of $5.00 spent today")
    }

    func testNoDatabaseIsReportedNotCrashed() async {
        for id in ["security.cve-feed", "security.kev-feed", "security.osv", "security.field-report-budget"] {
            let r = await run(id, db: nil)
            XCTAssertEqual(r.status, .attention, id)
            XCTAssertEqual(r.detail, "security.sqlite could not be opened", id)
        }
    }
}
