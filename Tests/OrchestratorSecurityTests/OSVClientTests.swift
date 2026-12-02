import XCTest
@testable import OrchestratorSecurity

/// Fixtures downloaded 2026-10-22:
///   curl -X POST https://api.osv.dev/v1/querybatch -d '{"queries":[
///     {"package":{"ecosystem":"npm","name":"undici"},"version":"6.19.8"},
///     {"package":{"ecosystem":"Go","name":"golang.org/x/net"},"version":"0.17.0"},
///     {"package":{"ecosystem":"PyPI","name":"requests"},"version":"2.31.0"},
///     {"package":{"ecosystem":"Debian:12","name":"openssl"},"version":"3.0.11-1~deb12u1"}]}'
///   curl https://api.osv.dev/v1/vulns/{GHSA-c76h-2ccp-4975,GO-2024-2687,GHSA-9hjg-9r4m-mvj7,DEBIAN-CVE-2024-0727}
final class OSVClientTests: XCTestCase {
    func testParsesRealQueryBatchResponse() throws {
        let pages = try OSVClient.parseQueryBatch(MatchingFixtures.data("osv-querybatch.json"))
        XCTAssertEqual(pages.count, 4)
        XCTAssertTrue(pages[0].hits.contains { $0.id == "GHSA-c76h-2ccp-4975" }, "undici 6.19.8")
        XCTAssertTrue(pages[1].hits.contains { $0.id == "GO-2024-2687" }, "x/net 0.17.0")
        XCTAssertTrue(pages[2].hits.contains { $0.id == "GHSA-9hjg-9r4m-mvj7" }, "requests 2.31.0")
        XCTAssertTrue(pages[3].hits.contains { $0.id == "DEBIAN-CVE-2024-0727" }, "openssl bookworm")
        XCTAssertNotNil(pages[0].hits.first?.modified)
        XCTAssertTrue(pages.allSatisfy { $0.nextPageToken == nil })
    }

    func testParsesGHSAWithCVEAliasAndCVSS() throws {
        let v = try MatchingFixtures.vuln("GHSA-c76h-2ccp-4975")
        XCTAssertEqual(v.cveID, "CVE-2025-22150")
        XCTAssertTrue(v.isGHSA)
        XCTAssertEqual(v.summary, "Use of Insufficiently Random Values in undici")
        XCTAssertEqual(v.cvssVector, "CVSS:3.1/AV:N/AC:H/PR:N/UI:R/S:U/C:H/I:H/A:N")
        XCTAssertEqual(v.cvssScore, 6.8)
        XCTAssertEqual(v.severity, .medium)
        XCTAssertEqual(v.affected.count, 3)
        XCTAssertEqual(v.affected.map(\.source), [.ghsa, .ghsa, .ghsa])
        XCTAssertEqual(v.affected[1].ecosystem, .npm)
        XCTAssertEqual(v.affected[1].package, "undici")
        XCTAssertEqual(v.affected[1].purl, "pkg:npm/undici")
        XCTAssertEqual(v.affected[1].ranges, [VersionRangeSpec(events: [.introduced("6.0.0"), .fixed("6.21.1")])])
        XCTAssertEqual(v.affected[1].fixedVersions, ["6.21.1"])
        XCTAssertEqual(OSVDate.parse("2026-09-10T03:50:56.329194144Z"), v.modified)
        XCTAssertTrue(v.references.contains("https://github.com/nodejs/undici/security/advisories/GHSA-c76h-2ccp-4975"))
    }

    func testParsesGoAdvisoryWithTwoIntervals() throws {
        let v = try MatchingFixtures.vuln("GO-2024-2687")
        XCTAssertEqual(v.cveID, "CVE-2023-45288")
        XCTAssertEqual(v.affected.first?.source, .osv)
        let stdlib = try XCTUnwrap(v.affected.first { $0.package == "stdlib" })
        XCTAssertEqual(stdlib.ranges.first?.events, [.introduced("0"), .fixed("1.21.9"), .introduced("1.22.0-0"), .fixed("1.22.2")])
        XCTAssertEqual(stdlib.fixedVersions, ["1.21.9", "1.22.2"])
        let xnet = try XCTUnwrap(v.affected.first { $0.package == "golang.org/x/net" })
        XCTAssertEqual(xnet.lowestFixed(above: "0.17.0", scheme: .go), "0.23.0")
        // No CVSS in the Go DB: severity stays unknown rather than guessed.
        XCTAssertNil(v.severity)
    }

    func testParsesPyPIAdvisoryWithVersionList() throws {
        let v = try MatchingFixtures.vuln("GHSA-9hjg-9r4m-mvj7")
        XCTAssertEqual(v.cveID, "CVE-2024-47081")
        XCTAssertEqual(v.aliases, ["CVE-2024-47081", "PYSEC-2026-1872"])
        let a = try XCTUnwrap(v.affected.first)
        XCTAssertEqual(a.ecosystem, .pypi)
        XCTAssertTrue(a.versions.contains("2.31.0"))
        XCTAssertTrue(a.affects(version: "2.31.0", scheme: .pep440))
        XCTAssertFalse(a.affects(version: "2.32.4", scheme: .pep440))
        XCTAssertEqual(v.severity, .medium)
    }

    func testParsesDebianAdvisoryUpstreamAsAlias() throws {
        let v = try MatchingFixtures.vuln("DEBIAN-CVE-2024-0727")
        XCTAssertEqual(v.cveID, "CVE-2024-0727")
        XCTAssertEqual(v.affected.map { $0.ecosystem?.rawValue }, ["Debian:12", "Debian:13", "Debian:14"])
        XCTAssertEqual(v.affected[0].purl, "pkg:deb/debian/openssl?arch=source&distro=bookworm")
        XCTAssertEqual(v.affected[0].lowestFixed(above: "3.0.11-1~deb12u1", scheme: .debian), "3.0.13-1~deb12u1")
        XCTAssertEqual(v.severity, .medium)
        XCTAssertEqual(v.cvssScore, 5.5)
    }

    func testSeverityFallsBackToDatabaseLabel() throws {
        let json: [String: Any] = ["id": "GHSA-x", "database_specific": ["severity": "HIGH"], "affected": [
            ["package": ["ecosystem": "npm", "name": "a"], "ranges": [["type": "SEMVER", "events": [["introduced": "0"]]]]],
        ]]
        let v = try OSVClient.parseVulnerability(JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(v.severity, .high)
        XCTAssertNil(v.cvssScore)
        XCTAssertEqual(v.affected.first?.fixedVersions, [])
    }

    func testGitRangesAreKeptButNotEvaluable() throws {
        let json: [String: Any] = ["id": "OSV-1", "affected": [
            ["package": ["ecosystem": "crates.io", "name": "a"],
             "ranges": [["type": "GIT", "repo": "https://x", "events": [["introduced": "0"], ["fixed": "abc"]]]]],
        ]]
        let v = try OSVClient.parseVulnerability(JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(v.affected.first?.ranges.first?.kind, .git)
        XCTAssertEqual(v.affected.first?.hasUsableRange, false)
        XCTAssertEqual(v.affected.first?.fixedVersions, [])
    }

    func testQueryBatchChunksFollowsPagesAndKeepsOrder() async throws {
        let fetcher = OSVFakeFetcher()
        let queries = (0..<1001).map { OSVQuery(ecosystem: .npm, name: "pkg\($0)", version: "1.0.0") }
        // First chunk: 1000 results, the second one has a page token.
        var first = [[String: Any]](repeating: [:], count: 1000)
        first[1] = ["vulns": [["id": "V-A", "modified": "2026-01-01T00:00:00Z"]], "next_page_token": "tok"]
        first[5] = ["vulns": [["id": "V-B"]]]
        fetcher.enqueue("/v1/querybatch", json: ["results": first])
        // The follow-up for query 1 only.
        fetcher.enqueue("/v1/querybatch", json: ["results": [["vulns": [["id": "V-C"]]]]])
        // Second chunk: the one leftover query.
        fetcher.enqueue("/v1/querybatch", json: ["results": [["vulns": [["id": "V-D"]]]]])

        let hits = try await OSVClient(fetcher: fetcher).queryBatch(queries)
        XCTAssertEqual(hits.count, 1001)
        XCTAssertEqual(hits[1].map(\.id), ["V-A", "V-C"])
        XCTAssertEqual(hits[5].map(\.id), ["V-B"])
        XCTAssertEqual(hits[1000].map(\.id), ["V-D"])
        XCTAssertEqual(hits[0], [])
        XCTAssertEqual(fetcher.calls.count, 3)
        let firstBody = try XCTUnwrap(fetcher.calls[0].body?["queries"] as? [[String: Any]])
        XCTAssertEqual(firstBody.count, 1000)
        XCTAssertEqual((firstBody[0]["package"] as? [String: Any])?["ecosystem"] as? String, "npm")
        XCTAssertEqual(firstBody[0]["version"] as? String, "1.0.0")
        let pageBody = try XCTUnwrap(fetcher.calls[1].body?["queries"] as? [[String: Any]])
        XCTAssertEqual(pageBody.count, 1)
        XCTAssertEqual(pageBody[0]["page_token"] as? String, "tok")
        XCTAssertEqual((pageBody[0]["package"] as? [String: Any])?["name"] as? String, "pkg1")
    }

    func testVulnerabilityFetchUsesIDPathAndSurfacesHTTPErrors() async throws {
        let fetcher = OSVFakeFetcher()
        fetcher.enqueue("/v1/vulns/GHSA-c76h-2ccp-4975", data: try MatchingFixtures.data("GHSA-c76h-2ccp-4975.json"))
        fetcher.enqueue("/v1/vulns/NOPE", status: 404, json: ["code": 5])
        let client = OSVClient(fetcher: fetcher)
        let v = try await client.vulnerability("GHSA-c76h-2ccp-4975")
        XCTAssertEqual(v.id, "GHSA-c76h-2ccp-4975")
        XCTAssertEqual(fetcher.calls.first?.request.httpMethod, "GET")
        do {
            _ = try await client.vulnerability("NOPE")
            XCTFail("expected an error")
        } catch let e as OSVError {
            XCTAssertEqual(e, .http(404))
        }
    }

    func testQueryFromInventorySkipsNonOSVEcosystems() {
        let scope = InventoryScope.thisMac
        XCTAssertNil(OSVQuery(InventoryItem(scope: scope, source: "nix profile", ecosystem: .nix, name: "openssl", version: "3.6.0")))
        let q = OSVQuery(InventoryItem(scope: scope, source: "Dockerfile", ecosystem: Ecosystem("Debian:12"), name: "openssl", version: "3.0.11-1"))
        XCTAssertEqual(q?.ecosystem.rawValue, "Debian:12")
    }

    func testOSVDateParsesNanosecondsAndPlain() {
        XCTAssertNotNil(OSVDate.parse("2026-09-10T03:50:56.329194144Z"))
        XCTAssertNotNil(OSVDate.parse("2025-01-21T21:10:47Z"))
        XCTAssertNotNil(OSVDate.parse("2024-01-26T09:15:07.637Z"))
        XCTAssertNil(OSVDate.parse("yesterday"))
    }

    /// `CVE_LIVE=1 swift test --filter OSVClientTests/testLiveQueryBatch`
    func testLiveQueryBatch() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CVE_LIVE"] == "1", "set CVE_LIVE=1")
        let client = OSVClient()
        let hits = try await client.queryBatch([OSVQuery(ecosystem: .npm, name: "undici", version: "6.19.8")])
        XCTAssertTrue(hits[0].contains { $0.id == "GHSA-c76h-2ccp-4975" })
        let v = try await client.vulnerability("GHSA-c76h-2ccp-4975")
        XCTAssertEqual(v.cveID, "CVE-2025-22150")
    }
}
