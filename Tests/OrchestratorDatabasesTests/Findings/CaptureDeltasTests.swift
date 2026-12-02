import XCTest
@testable import OrchestratorDatabases

final class CaptureDeltasTests: XCTestCase {
    typealias F = Fixture

    func testDeltasSumConsecutiveReadings() {
        let w = F.window([
            F.reading(at: 0, statements: [F.stmt(1, "SELECT 1", calls: 100, ms: 1_000, rows: 100), F.stmt(2, "SELECT 2", calls: 10, ms: 50)]),
            F.reading(at: 1, statements: [F.stmt(1, calls: 160, ms: 1_600, rows: 160), F.stmt(2, calls: 10, ms: 50)]),
            F.reading(at: 2, statements: [F.stmt(1, calls: 200, ms: 2_000, rows: 200), F.stmt(2, calls: 12, ms: 70)]),
        ], hours: 2)
        XCTAssertEqual(w.statements.count, 2)
        XCTAssertEqual(w.statements[0].queryID, 1)
        XCTAssertEqual(w.statements[0].calls, 100)
        XCTAssertEqual(w.statements[0].totalTimeMs, 1_000, accuracy: 0.001)
        XCTAssertEqual(w.statements[0].rows, 100)
        // The text comes from the first reading that stored it.
        XCTAssertEqual(w.statements[0].query, "SELECT 1")
        XCTAssertEqual(w.statements[1].calls, 2)
        XCTAssertEqual(w.hourly.count, 2)
        XCTAssertEqual(w.hourly[0]!, 600, accuracy: 0.001)
        XCTAssertEqual(w.hourly[1]!, 420, accuracy: 0.001)
        XCTAssertFalse(w.restarted)
        XCTAssertFalse(w.statsReset)
        XCTAssertEqual(w.evicted, 0)
        let s = w.summary()
        XCTAssertEqual(s.queryShapes, 2)
        XCTAssertEqual(s.calls, 102)
        XCTAssertEqual(s.topFiveShare, 1, accuracy: 0.0001)
    }

    func testRestartCountsTheLaterValuesWholeAndIsFlagged() {
        let restartedAt = F.t0.addingTimeInterval(5_000)
        let w = F.window([
            F.reading(at: 0, statements: [F.stmt(1, "q", calls: 1_000, ms: 10_000)], tables: [F.table("t", seq: 500)],
                      indexes: [F.index("i", table: "t", scans: 900)]),
            F.reading(at: 2, started: restartedAt, statements: [F.stmt(1, calls: 30, ms: 300)], tables: [F.table("t", seq: 7)],
                      indexes: [F.index("i", table: "t", scans: 4)]),
        ], hours: 2)
        XCTAssertTrue(w.restarted)
        XCTAssertEqual(w.statements.first?.calls, 30)
        XCTAssertEqual(w.statements.first?.totalTimeMs ?? 0, 300, accuracy: 0.001)
        XCTAssertEqual(w.table("public", "t")?.seqScan, 7)
        XCTAssertEqual(w.indexes.first?.idxScan, 4)
    }

    func testStatsResetIsFlaggedAndNeverNegative() {
        let w = F.window([
            F.reading(at: 0, reset: F.t0.addingTimeInterval(-86_400), statements: [F.stmt(1, "q", calls: 1_000, ms: 10_000)]),
            F.reading(at: 1, reset: F.t0.addingTimeInterval(1_800), statements: [F.stmt(1, calls: 40, ms: 400)]),
        ], hours: 1)
        XCTAssertTrue(w.statsReset)
        XCTAssertEqual(w.statements.first?.calls, 40)
        XCTAssertGreaterThanOrEqual(w.totalTimeMs, 0)
    }

    func testOneEntryResetWithoutAFlagStillCountsFromZero() {
        // pg_stat_statements_reset(userid, dbid, queryid) resets one entry
        // without moving stats_reset.
        let w = F.window([
            F.reading(at: 0, statements: [F.stmt(1, "q", calls: 1_000, ms: 10_000)], tables: [F.table("t", seq: 900)]),
            F.reading(at: 1, statements: [F.stmt(1, calls: 5, ms: 50)], tables: [F.table("t", seq: 3)]),
        ], hours: 1)
        XCTAssertEqual(w.statements.first?.calls, 5)
        XCTAssertEqual(w.statements.first?.totalTimeMs ?? 0, 50, accuracy: 0.001)
        XCTAssertEqual(w.table("public", "t")?.seqScan, 3)
    }

    func testEvictionFromDeallocAndFromVanishedShapes() {
        let withInfo = F.window([
            F.reading(at: 0, dealloc: 10, statements: [F.stmt(1, "a", calls: 5, ms: 5), F.stmt(2, "b", calls: 5, ms: 5)]),
            F.reading(at: 1, dealloc: 13, statements: [F.stmt(1, calls: 6, ms: 6)]),
            // Shape 2 comes back after its eviction: its counts start again.
            F.reading(at: 2, dealloc: 13, statements: [F.stmt(1, calls: 6, ms: 6), F.stmt(2, calls: 2, ms: 9)]),
        ], hours: 2)
        XCTAssertEqual(withInfo.evicted, 3)
        XCTAssertEqual(withInfo.statements.first { $0.queryID == 2 }?.calls, 2)
        XCTAssertEqual(withInfo.statements.first { $0.queryID == 2 }?.query, "b")

        let withoutInfo = F.window([
            F.reading(at: 0, statements: [F.stmt(1, "a", calls: 5, ms: 5), F.stmt(2, "b", calls: 5, ms: 5)]),
            F.reading(at: 1, statements: [F.stmt(1, calls: 6, ms: 6)]),
        ], hours: 1)
        XCTAssertEqual(withoutInfo.evicted, 1)
    }

    func testHourlySpreadsAMissedHourAndLeavesUnreachedHoursNil() {
        // Readings at 0 h, 1 h, then 3 h (the Mac slept through 2 h); a 4 h
        // window still running.
        let w = F.window([
            F.reading(at: 0, statements: [F.stmt(1, "q", calls: 0, ms: 0)]),
            F.reading(at: 1, statements: [F.stmt(1, calls: 10, ms: 100)]),
            F.reading(at: 3, statements: [F.stmt(1, calls: 30, ms: 500)]),
        ], hours: 4)
        XCTAssertEqual(w.hourly.count, 4)
        XCTAssertEqual(w.hourly[0]!, 100, accuracy: 0.001)
        XCTAssertEqual(w.hourly[1]!, 200, accuracy: 0.001)
        XCTAssertEqual(w.hourly[2]!, 200, accuracy: 0.001)
        XCTAssertNil(w.hourly[3])
        XCTAssertEqual(w.covered, 3 * 3_600, accuracy: 0.001)
        XCTAssertEqual(w.perDay(30), 240, accuracy: 0.001)
    }

    func testFewerThanTwoReadingsIsNoWindow() {
        XCTAssertNil(CaptureDeltas.window([F.reading(at: 0)], start: F.t0, end: F.t0.addingTimeInterval(3_600)))
    }

    func testCompactTextsStoresEachTextOnce() {
        var stored = Set<StatementKey>()
        var first = F.reading(at: 0, statements: [F.stmt(1, "SELECT a", calls: 1, ms: 1)])
        var second = F.reading(at: 1, statements: [F.stmt(1, "SELECT a", calls: 2, ms: 2), F.stmt(2, "SELECT b", calls: 1, ms: 1)])
        ReadingQueries.compactTexts(&first, alreadyStored: &stored)
        ReadingQueries.compactTexts(&second, alreadyStored: &stored)
        XCTAssertEqual(first.statements[0].query, "SELECT a")
        XCTAssertEqual(second.statements[0].query, "")
        XCTAssertEqual(second.statements[1].query, "SELECT b")
        let w = F.window([first, second], hours: 1)
        XCTAssertEqual(Set(w.statements.map(\.query)), ["SELECT a", "SELECT b"])
    }

    func testScheduleCountsMissedSlots() {
        let start = F.t0
        let end = start.addingTimeInterval(24 * 3_600)
        let h: TimeInterval = 3_600
        func at(_ hours: Double) -> Date { start.addingTimeInterval(hours * h) }
        XCTAssertEqual(CaptureSchedule.nextReading(start: start, end: end, last: at(0), hour: h), at(1))
        XCTAssertEqual(CaptureSchedule.nextReading(start: start, end: end, last: at(23.01), hour: h), end)
        XCTAssertEqual(CaptureSchedule.missed(start: start, end: end, last: at(1), now: at(2.01), hour: h, final: false), 0)
        XCTAssertEqual(CaptureSchedule.missed(start: start, end: end, last: at(3.2), now: at(5.5), hour: h, final: false), 1)
        XCTAssertEqual(CaptureSchedule.missed(start: start, end: end, last: at(23), now: at(24), hour: h, final: true), 0)
        XCTAssertEqual(CaptureSchedule.missed(start: start, end: end, last: at(21), now: at(30), hour: h, final: true), 2)
        let next = CaptureSchedule.nextWeekly(after: start, now: start.addingTimeInterval(15 * 86_400))
        XCTAssertEqual(next, start.addingTimeInterval(21 * 86_400))
    }

    func testSamplerCountsExecutionsAndTime() {
        var s = ActivitySampler()
        let q = "SELECT * FROM t WHERE id = 42 AND name = 'o''brien'"
        let started = F.t0
        s.add([.init(pid: 1, queryID: nil, queryStart: started, query: q, userID: 1)], intervalMs: 1_000)
        s.add([.init(pid: 1, queryID: nil, queryStart: started, query: q, userID: 1)], intervalMs: 1_000)
        s.add([.init(pid: 1, queryID: nil, queryStart: started.addingTimeInterval(5), query: "SELECT * FROM t WHERE id = 7 AND name = 'x'", userID: 1)],
              intervalMs: 1_000)
        XCTAssertEqual(s.snapshot.count, 1)
        XCTAssertEqual(s.snapshot[0].calls, 2)
        XCTAssertEqual(s.snapshot[0].totalExecTimeMs, 3_000, accuracy: 0.001)
        XCTAssertEqual(s.snapshot[0].query, "SELECT * FROM t WHERE id = $1 AND name = $2")
        // Seeded from a reading, the counters keep growing.
        var resumed = ActivitySampler(seed: s.snapshot)
        resumed.add([.init(pid: 2, queryID: nil, queryStart: started, query: q, userID: 1)], intervalMs: 1_000)
        XCTAssertEqual(resumed.snapshot[0].calls, 3)
        XCTAssertEqual(ActivitySampler.normalize("select 3.5,  x2  from t2 where a = 'z';"), "select $1, x2 from t2 where a = $2")
    }
}
