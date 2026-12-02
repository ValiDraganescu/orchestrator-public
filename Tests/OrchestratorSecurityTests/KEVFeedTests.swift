import XCTest
@testable import OrchestratorSecurity

/// The KEV catalogue diff over a trimmed real catalogue (three entries).
final class KEVFeedTests: XCTestCase {
    var fetcher: FakeFetcher!
    var db: SecurityDatabase!
    var feed: KEVFeed!

    override func setUpWithError() throws {
        fetcher = FakeFetcher()
        db = try makeDatabase()
        fetcher.set(KEVFeed.catalogURL, body: try Fixtures.data("kev-trimmed"), headers: ["ETag": "\"kev-1\""])
        let records = CVEFeed(database: db, fetcher: fetcher)
        feed = KEVFeed(database: db, fetcher: fetcher, records: records)
    }

    func testNewEntriesAreMarkedMissingRecordsFetchedOrStubbed() async throws {
        try db.upsert(try Fixtures.record("CVE-2024-4577"))
        // CVE-2024-27198 is fetched from CVE Services; CVE-2021-44228 is not reachable.
        fetcher.set(CVEFeed.recordServiceURL.appendingPathComponent("CVE-2024-27198"), body: try Fixtures.record("CVE-2024-4577", as: "CVE-2024-27198"))
        fetcher.set(CVEFeed.recordServiceURL.appendingPathComponent("CVE-2021-44228"), status: 503)

        let result = await feed.poll()
        XCTAssertNil(result.error)
        XCTAssertEqual(Set(result.added), ["CVE-2024-4577", "CVE-2024-27198", "CVE-2021-44228"])
        XCTAssertEqual(result.catalogVersion, "2026.10.21")

        let php = try XCTUnwrap(db.summary(id: "CVE-2024-4577"))
        XCTAssertTrue(php.isKEV)
        XCTAssertEqual(php.kevAddedAt, KEVFeed.day("2024-06-12"))
        XCTAssertEqual(php.kevDueAt, KEVFeed.day("2024-07-03"))
        XCTAssertTrue(php.kevRansomware)
        XCTAssertEqual(php.title, (try Fixtures.record("CVE-2024-4577")).summary.title, "the stored record is untouched")

        let teamcity = try XCTUnwrap(db.summary(id: "CVE-2024-27198"))
        XCTAssertTrue(teamcity.isKEV)
        XCTAssertEqual(teamcity.assigner, "php", "fetched through CVE Services (the relabelled fixture)")

        let log4j = try XCTUnwrap(db.summary(id: "CVE-2021-44228"))
        XCTAssertTrue(log4j.isKEV)
        XCTAssertEqual(log4j.title, "Apache Log4j2 Remote Code Execution Vulnerability")
        XCTAssertFalse(log4j.summary.isEmpty)
        XCTAssertEqual(db.affected(cveIDs: ["CVE-2021-44228"]).first?.package.product, "Log4j2")

        let state = try XCTUnwrap(db.feedState(.kev))
        XCTAssertEqual(state.cursor, "2026.10.21")
        XCTAssertEqual(state.etag, "\"kev-1\"")
        XCTAssertEqual(db.kevCVEIDs().count, 3)
    }

    func testSecondPassAddsNothingAndHonoursETag() async throws {
        fetcher.route(prefix: CVEFeed.recordServiceURL.absoluteString) { _ in .init(status: 404, body: Data(), headers: [:]) }
        _ = await feed.poll()
        let again = await feed.poll()
        XCTAssertEqual(again.added, [], "already marked")
        fetcher.set(KEVFeed.catalogURL, status: 304)
        let cached = await feed.poll()
        XCTAssertTrue(cached.notModified)
        XCTAssertEqual(fetcher.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"kev-1\"")
    }

    func testCatalogueFetchFailureIsReported() async throws {
        fetcher.set(KEVFeed.catalogURL, status: 502)
        let result = await feed.poll()
        XCTAssertNotNil(result.error)
        XCTAssertEqual(result.added, [])
        XCTAssertEqual(db.feedState(.kev)?.lastError, result.error)
    }

    func testDayParsing() {
        let d = KEVFeed.day("2021-11-03")!
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(c.component(.year, from: d), 2021)
        XCTAssertEqual(c.component(.day, from: d), 3)
        XCTAssertNil(KEVFeed.day("soon"))
    }
}
