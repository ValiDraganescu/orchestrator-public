import XCTest
@testable import OrchestratorSecurity

final class EPSSClientTests: XCTestCase {
    func testParsesTheFIRSTAnswer() throws {
        let scores = try EPSSClient.parse(try Fixtures.data("epss-three"))
        XCTAssertEqual(scores.count, 3)
        XCTAssertEqual(scores["CVE-2021-44228"]?.epss ?? 0, 0.99999, accuracy: 0.000001)
        XCTAssertEqual(scores["CVE-2024-3094"]?.percentile ?? 0, 0.99808, accuracy: 0.000001)
        XCTAssertEqual(scores["CVE-2025-0001"]?.date, "2026-10-21")
    }

    func testBatchesOfOneHundredAndWritesScores() async throws {
        let fetcher = FakeFetcher()
        let db = try makeDatabase()
        try db.upsert(try Fixtures.record("CVE-2024-3094"))
        let ids = (1...150).map { "CVE-2026-\($0)" } + ["CVE-2024-3094", "CVE-2024-3094"]
        fetcher.route(prefix: EPSSClient.endpoint.absoluteString) { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "cve" }!.value!
            let asked = query.split(separator: ",").map(String.init)
            let rows = asked.filter { $0 == "CVE-2024-3094" || $0 == "CVE-2026-7" }
                .map { "{\"cve\":\"\($0)\",\"epss\":\"0.5\",\"percentile\":\"0.9\",\"date\":\"2026-10-21\"}" }
            return .init(status: 200, body: Data("{\"status\":\"OK\",\"data\":[\(rows.joined(separator: ","))]}".utf8), headers: [:])
        }
        let client = EPSSClient(fetcher: fetcher)
        let written = try await client.refresh(cveIDs: ids, into: db)
        XCTAssertEqual(fetcher.requests.count, 2, "151 unique ids → two calls")
        let sizes = fetcher.requests.map { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)!.queryItems!.first!.value!.split(separator: ",").count }
        XCTAssertEqual(sizes, [100, 51])
        XCTAssertEqual(written, 2)
        XCTAssertEqual(db.summary(id: "CVE-2024-3094")?.epss, 0.5)
        XCTAssertEqual(db.summary(id: "CVE-2024-3094")?.epssPercentile, 0.9)
        XCTAssertNotNil(db.feedState(.epss)?.lastOKAt)
    }

    func testHTTPErrorThrows() async {
        let fetcher = FakeFetcher()
        fetcher.route(prefix: EPSSClient.endpoint.absoluteString) { _ in .init(status: 429, body: Data(), headers: [:]) }
        do {
            _ = try await EPSSClient(fetcher: fetcher).scores(for: ["CVE-1"])
            XCTFail("expected a throw")
        } catch {
        }
    }
}

final class NVDClientTests: XCTestCase {
    func testParsesTheNVDAnswerPreferringPrimary() throws {
        let results = try NVDClient.parse(try Fixtures.data("nvd-CVE-2024-3094"))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].cveID, "CVE-2024-3094")
        XCTAssertEqual(results[0].score, 10.0)
        XCTAssertEqual(results[0].version, "3.1")
        XCTAssertEqual(results[0].vector, "CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:C/C:H/I:H/A:H")
        XCTAssertEqual(results[0].status, "Modified")
    }

    func testEnrichScoresAnUnscoredRecordOncePerTwelveHours() async throws {
        let fetcher = FakeFetcher()
        let db = try makeDatabase()
        var record = try Fixtures.record("CVE-2026-94140")   // unscored by its CNA
        record.summary.id = "CVE-2024-3094"
        try db.upsert(record)
        XCTAssertNil(db.summary(id: "CVE-2024-3094")?.cvssScore)
        fetcher.route(prefix: NVDClient.endpoint.absoluteString) { _ in .init(status: 200, body: try! Fixtures.data("nvd-CVE-2024-3094"), headers: [:]) }

        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let client = NVDClient(fetcher: fetcher, apiKey: "secret", now: { now })
        let first = try await client.enrich(cveID: "CVE-2024-3094", into: db)
        XCTAssertEqual(first?.score, 10.0)
        XCTAssertEqual(db.summary(id: "CVE-2024-3094")?.cvssScore, 10.0)
        XCTAssertEqual(db.summary(id: "CVE-2024-3094")?.severity, .critical)
        XCTAssertEqual(fetcher.requests.count, 1)
        XCTAssertEqual(fetcher.requests[0].value(forHTTPHeaderField: "apiKey"), "secret")
        XCTAssertEqual(fetcher.requests[0].url?.query, "cveId=CVE-2024-3094")

        now = now.addingTimeInterval(6 * 3600)
        let throttled = try await client.enrich(cveID: "CVE-2024-3094", into: db)
        XCTAssertNil(throttled)
        XCTAssertEqual(fetcher.requests.count, 1)

        now = now.addingTimeInterval(7 * 3600)
        _ = try await client.enrich(cveID: "CVE-2024-3094", into: db)
        XCTAssertEqual(fetcher.requests.count, 2)
        _ = try await client.enrich(cveID: "CVE-2024-3094", into: db, force: true)
        XCTAssertEqual(fetcher.requests.count, 3)
    }

    func testEnrichDoesNotOverrideTheCNAScore() async throws {
        let fetcher = FakeFetcher()
        let db = try makeDatabase()
        try db.upsert(try Fixtures.record("CVE-2024-3094"))   // the CNA scored it 10.0
        try db.setCVSS(cveID: "CVE-2024-3094", score: 5.0, vector: nil, onlyIfMissing: false)
        fetcher.route(prefix: NVDClient.endpoint.absoluteString) { _ in .init(status: 200, body: try! Fixtures.data("nvd-CVE-2024-3094"), headers: [:]) }
        _ = try await NVDClient(fetcher: fetcher).enrich(cveID: "CVE-2024-3094", into: db)
        XCTAssertEqual(db.summary(id: "CVE-2024-3094")?.cvssScore, 5.0)
    }

    func testFailedLookupStillMarksCheckedAndThrows() async throws {
        let fetcher = FakeFetcher()
        let db = try makeDatabase()
        try db.upsert(try Fixtures.record("CVE-2026-94140"))
        fetcher.route(prefix: NVDClient.endpoint.absoluteString) { _ in .init(status: 503, body: Data(), headers: [:]) }
        do {
            _ = try await NVDClient(fetcher: fetcher).enrich(cveID: "CVE-2026-94140", into: db)
            XCTFail("expected a throw")
        } catch {
        }
        XCTAssertNotNil(db.nvdCheckedAt(cveID: "CVE-2026-94140"), "a failing NVD is not hammered")
    }
}

/// Opt-in: `CVE_LIVE=1 swift test --filter CVELiveTests`.
final class CVELiveTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CVE_LIVE"] == "1", "set CVE_LIVE=1 to hit the network")
    }

    func testDeltaLogAndOneRecord() async throws {
        let db = try makeDatabase()
        let feed = CVEFeed(database: db, fetcher: URLSessionFetcher())
        let (data, response) = try await URLSessionFetcher().fetch(URLRequest(url: CVEFeed.deltaLogURL))
        XCTAssertEqual(response.statusCode, 200)
        let batches = try CVEFeed.parseDeltaLog(data)
        XCTAssertGreaterThan(batches.count, 100)
        let record = try await feed.fetchRecord(id: "CVE-2024-3094")
        XCTAssertEqual(record.summary.cvssScore, 10.0)
    }

    func testEPSS() async throws {
        let scores = try await EPSSClient().scores(for: ["CVE-2021-44228"])
        XCTAssertGreaterThan(scores["CVE-2021-44228"]?.epss ?? 0, 0.9)
    }
}
