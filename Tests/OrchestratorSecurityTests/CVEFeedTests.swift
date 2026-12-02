import XCTest
@testable import OrchestratorSecurity

/// The deltaLog poller over the trimmed real log (four batches of
/// 2026-10-21, 6 entries each) and canned records.
final class CVEFeedTests: XCTestCase {
    static let recordsPrefix = "https://raw.githubusercontent.com/CVEProject/cvelistV5/main/cves/"
    /// Fixed "now": a few hours after the log's newest batch.
    static let now = CVEDate.parse("2026-10-22T00:00:00.000Z")!
    static let batchTimes = ["2026-10-21T20:53:34.449Z", "2026-10-21T20:59:16.162Z", "2026-10-21T21:13:57.296Z", "2026-10-21T21:26:28.869Z"]

    var fetcher: FakeFetcher!
    var db: SecurityDatabase!

    override func setUpWithError() throws {
        fetcher = FakeFetcher()
        db = try makeDatabase()
        fetcher.set(CVEFeed.deltaLogURL, body: try Fixtures.data("deltaLog-trimmed"), headers: ["ETag": "\"log-v1\""])
        try serveRecords()
    }

    /// Every `githubLink` in the trimmed log answers with the matching
    /// fixture, or the Pillow record relabelled.
    private func serveRecords() throws {
        let template = try Fixtures.data("CVE-2026-96636")
        let templateText = String(decoding: template, as: UTF8.self)
        fetcher.route(prefix: Self.recordsPrefix) { request in
            let file = request.url!.lastPathComponent
            let id = String(file.dropLast(5))
            if let data = try? Fixtures.data(id) { return .init(status: 200, body: data, headers: [:]) }
            return .init(status: 200, body: Data(templateText.replacingOccurrences(of: "CVE-2026-96636", with: id).utf8), headers: [:])
        }
    }

    /// Record fetches only (the deltaLog shares the prefix).
    private var recordRequests: [URLRequest] {
        fetcher.requests(to: Self.recordsPrefix).filter { $0.url!.lastPathComponent.hasPrefix("CVE-") }
    }

    private func makeFeed(now: Date = CVEFeedTests.now) -> CVEFeed {
        CVEFeed(database: db, fetcher: fetcher, now: { now })
    }

    func testFirstRunAppliesEveryBatchOldestFirstAndStoresCursorAndETag() async throws {
        let feed = makeFeed()
        let result = await feed.poll()
        XCTAssertNil(result.error)
        XCTAssertFalse(result.notModified)
        XCTAssertFalse(result.windowReset)
        XCTAssertEqual(result.batchesApplied, 4)
        XCTAssertEqual(result.changedIDs.count, 24)
        XCTAssertEqual(Array(result.changedIDs.prefix(2)), ["CVE-2026-82987", "CVE-2026-96638"], "the oldest batch's entries come first")
        XCTAssertEqual(result.changedIDs.last, "CVE-2026-111714", "the newest batch's last entry comes last")
        XCTAssertEqual(result.nextDelay, CVEFeed.pollInterval)
        XCTAssertEqual(db.recordCount(), 24)
        XCTAssertEqual(db.summary(id: "CVE-2026-114381")?.assigner, "VulDB")
        XCTAssertEqual(db.summary(id: "CVE-2026-96636")?.assigner, "GitHub_M")

        let state = try XCTUnwrap(db.feedState(.cveList))
        XCTAssertEqual(state.cursor, Self.batchTimes.last)
        XCTAssertEqual(state.etag, "\"log-v1\"")
        XCTAssertNil(state.lastError)
        XCTAssertEqual(state.lastOKAt, Self.now)
        XCTAssertEqual(state.nextDueAt, Self.now.addingTimeInterval(CVEFeed.pollInterval))
        XCTAssertEqual(recordRequests.count, 24)
    }

    func testUnchangedLogIsA304NoOp() async throws {
        let feed = makeFeed()
        _ = await feed.poll()
        fetcher.set(CVEFeed.deltaLogURL, status: 304)
        let before = fetcher.requests.count
        let result = await feed.poll()
        XCTAssertTrue(result.notModified)
        XCTAssertEqual(result.changedIDs, [])
        XCTAssertEqual(fetcher.requests.count, before + 1, "one conditional GET, no record fetches")
        XCTAssertEqual(fetcher.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"log-v1\"")
        XCTAssertEqual(db.feedState(.cveList)?.cursor, Self.batchTimes.last)
    }

    func testRestartResumesFromTheStoredCursor() async throws {
        _ = await makeFeed().poll()
        // A fresh actor (app relaunch) sees a changed log that holds nothing newer.
        fetcher.set(CVEFeed.deltaLogURL, body: try Fixtures.data("deltaLog-trimmed"), headers: ["ETag": "\"log-v2\""])
        let before = recordRequests.count
        let result = await makeFeed().poll()
        XCTAssertNil(result.error)
        XCTAssertEqual(result.batchesApplied, 0)
        XCTAssertEqual(recordRequests.count, before)
        XCTAssertEqual(db.feedState(.cveList)?.etag, "\"log-v2\"")
    }

    func testOnlyBatchesNewerThanTheCursorApply() async throws {
        try db.putFeedState(FeedState(source: .cveList, cursor: Self.batchTimes[1]))
        let result = await makeFeed().poll()
        XCTAssertEqual(result.batchesApplied, 2)
        XCTAssertEqual(result.changedIDs.count, 12)
        XCTAssertEqual(result.changedIDs.first, "CVE-2026-114380")
        XCTAssertEqual(db.feedState(.cveList)?.cursor, Self.batchTimes[3])
    }

    func testFailedBatchKeepsTheCursorAtTheLastGoodBatchAndBacksOff() async throws {
        // The third batch's first record 500s.
        fetcher.set(Self.recordsPrefix + "2026/114xxx/CVE-2026-114380.json", status: 500)
        let feed = makeFeed()
        let result = await feed.poll()
        XCTAssertNotNil(result.error)
        XCTAssertEqual(result.batchesApplied, 2)
        XCTAssertEqual(result.changedIDs.count, 12)
        XCTAssertEqual(result.nextDelay, CVEFeed.minimumBackoff)
        XCTAssertEqual(db.recordCount(), 12)
        let state = try XCTUnwrap(db.feedState(.cveList))
        XCTAssertEqual(state.cursor, Self.batchTimes[1])
        XCTAssertNil(state.etag, "a partially applied log is refetched next time")
        XCTAssertNotNil(state.lastError)
        XCTAssertEqual(state.nextDueAt, Self.now.addingTimeInterval(CVEFeed.minimumBackoff))

        // Still failing: 60 s, 120 s, … capped at 30 min.
        var delays: [TimeInterval] = []
        for _ in 0..<8 { delays.append(await feed.poll().nextDelay) }
        XCTAssertEqual(delays, [60, 120, 240, 480, 960, 1800, 1800, 1800])

        // Recovery: the remaining two batches apply and the backoff resets.
        fetcher.set(Self.recordsPrefix + "2026/114xxx/CVE-2026-114380.json", body: try Fixtures.record("CVE-2026-96636", as: "CVE-2026-114380"))
        let recovered = await feed.poll()
        XCTAssertNil(recovered.error)
        XCTAssertEqual(recovered.batchesApplied, 2)
        XCTAssertEqual(recovered.nextDelay, CVEFeed.pollInterval)
        XCTAssertEqual(db.recordCount(), 24)
        XCTAssertEqual(db.feedState(.cveList)?.cursor, Self.batchTimes[3])
        XCTAssertEqual(db.feedState(.cveList)?.etag, "\"log-v1\"")
    }

    func testRateLimitedAndOfflineLogFetchesBackOff() async throws {
        fetcher.set(CVEFeed.deltaLogURL, status: 429)
        let feed = makeFeed()
        let limited = await feed.poll()
        XCTAssertNotNil(limited.error)
        XCTAssertEqual(limited.nextDelay, 30)
        XCTAssertEqual(limited.batchesApplied, 0)
        fetcher.failure = FakeFetcher.Failure.offline
        let offline = await feed.poll()
        XCTAssertNotNil(offline.error)
        XCTAssertEqual(offline.nextDelay, 60)
        XCTAssertEqual(db.feedState(.cveList)?.cursor, CVEDate.format(Self.now.addingTimeInterval(-CVEFeed.initialLookback)),
                       "the first-run cursor is persisted even when the first fetch fails")
    }

    func testCursorOutsideTheWindowResetsToSevenDays() async throws {
        let stale = Self.now.addingTimeInterval(-40 * 24 * 3600)
        try db.putFeedState(FeedState(source: .cveList, cursor: CVEDate.format(stale)))
        let result = await makeFeed().poll()
        XCTAssertTrue(result.windowReset)
        XCTAssertEqual(result.batchesApplied, 4)
        XCTAssertEqual(db.feedState(.cveList)?.cursor, Self.batchTimes[3])
    }

    func testCursorInsideTheWindowButBeforeTheLogIsNotAReset() async throws {
        let recent = Self.now.addingTimeInterval(-10 * 24 * 3600)
        try db.putFeedState(FeedState(source: .cveList, cursor: CVEDate.format(recent)))
        let result = await makeFeed().poll()
        XCTAssertFalse(result.windowReset)
        XCTAssertEqual(result.batchesApplied, 4)
    }

    func testUndecodableRecordIsSkippedNotRetriedForever() async throws {
        fetcher.set(Self.recordsPrefix + "2026/114xxx/CVE-2026-114380.json", body: Data("404: Not Found".utf8))
        let result = await makeFeed().poll()
        XCTAssertNil(result.error)
        XCTAssertEqual(result.batchesApplied, 4)
        XCTAssertEqual(result.changedIDs.count, 23)
        XCTAssertNil(db.summary(id: "CVE-2026-114380"))
    }

    func testFetchRecordByIDUsesCVEServices() async throws {
        fetcher.set(CVEFeed.recordServiceURL.appendingPathComponent("CVE-2024-3094"), body: try Fixtures.data("CVE-2024-3094"))
        let record = try await makeFeed().fetchRecord(id: "CVE-2024-3094")
        XCTAssertEqual(record.summary.id, "CVE-2024-3094")
        XCTAssertEqual(fetcher.requests.last?.url?.absoluteString, "https://cveawg.mitre.org/api/cve/CVE-2024-3094")
    }

    func testDeltaLogParsingDedupesAndKeepsOrder() throws {
        let batches = try CVEFeed.parseDeltaLog(try Fixtures.data("deltaLog-trimmed"))
        XCTAssertEqual(batches.count, 4)
        XCTAssertEqual(batches.map(\.fetchTimeText), Self.batchTimes.reversed(), "the log is newest first as published")
        XCTAssertEqual(batches[0].entries.map(\.cveId), ["CVE-2026-114381", "CVE-2026-114501", "CVE-2026-91403", "CVE-2026-111704", "CVE-2026-111709", "CVE-2026-111714"])
        let dup = Data("""
        [{"fetchTime":"2026-10-21T21:26:28.869Z","numberOfChanges":2,
          "new":[{"cveId":"CVE-1","githubLink":"https://x/a.json"}],
          "updated":[{"cveId":"CVE-1","githubLink":"https://x/b.json"},{"cveId":"CVE-2"}],"error":[]}]
        """.utf8)
        let parsed = try CVEFeed.parseDeltaLog(dup)
        XCTAssertEqual(parsed[0].entries.map(\.cveId), ["CVE-1"], "one entry per CVE, entries without a link dropped")
        XCTAssertEqual(parsed[0].entries[0].githubLink.absoluteString, "https://x/b.json", "the later entry wins")
        XCTAssertThrowsError(try CVEFeed.parseDeltaLog(Data("<html>".utf8)))
    }
}
