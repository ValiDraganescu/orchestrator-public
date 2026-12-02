import XCTest
@testable import OrchestratorSecurity

/// CVE JSON 5 decoding over real records, one per shape the CNAs produce.
final class CVERecordTests: XCTestCase {
    func testGitHubLessThanString() throws {
        let r = try Fixtures.record("CVE-2026-96636")
        XCTAssertEqual(r.summary.id, "CVE-2026-96636")
        XCTAssertEqual(r.summary.assigner, "GitHub_M")
        XCTAssertEqual(r.summary.state, "PUBLISHED")
        XCTAssertFalse(r.summary.title.isEmpty)
        XCTAssertFalse(r.summary.summary.isEmpty)
        XCTAssertNotNil(r.summary.publishedAt)
        XCTAssertNotNil(r.summary.updatedAt)
        XCTAssertEqual(r.affected.count, 1)
        let a = r.affected[0]
        XCTAssertEqual(a.vendor, "python-pillow")
        XCTAssertEqual(a.product, "Pillow")
        XCTAssertEqual(a.ranges, [VersionRangeSpec(events: [.introduced("0"), .fixed("13.0.0")])])
        XCTAssertEqual(a.fixedVersions, ["13.0.0"])
        XCTAssertTrue(r.hasFixSignal)
        XCTAssertNotNil(r.summary.cvssScore)
        XCTAssertNotNil(r.summary.severity)
        XCTAssertTrue(r.summary.cvssVector?.hasPrefix("CVSS:3.1/") == true)
    }

    func testGitHubCommaRanges() throws {
        let r = try Fixtures.record("CVE-2025-29927")
        let a = try XCTUnwrap(r.affected.first)
        XCTAssertEqual(a.product, "next.js")
        XCTAssertEqual(a.ranges.count, 4)
        XCTAssertTrue(a.ranges.contains(VersionRangeSpec(events: [.introduced("15.0.0"), .fixed("15.2.3")])))
        XCTAssertTrue(a.ranges.contains(VersionRangeSpec(events: [.introduced("11.1.4"), .fixed("12.3.5")])))
        XCTAssertEqual(a.fixedVersions, ["12.3.5", "13.5.9", "14.2.25", "15.2.3"])
        XCTAssertEqual(r.summary.ssvcExploitation, "none")
        XCTAssertEqual(r.summary.ssvcAutomatable, "yes")
    }

    func testVersionExpressionParsing() {
        XCTAssertEqual(CVERecord.parseVersionExpression("< 6.21.3").ranges, [VersionRangeSpec(events: [.introduced("0"), .fixed("6.21.3")])])
        XCTAssertEqual(CVERecord.parseVersionExpression(">= 1.0.0, < 1.2.3").ranges, [VersionRangeSpec(events: [.introduced("1.0.0"), .fixed("1.2.3")])])
        XCTAssertEqual(CVERecord.parseVersionExpression("<= 2.0").ranges, [VersionRangeSpec(events: [.introduced("0"), .lastAffected("2.0")])])
        XCTAssertEqual(CVERecord.parseVersionExpression(">= 3.0").ranges, [VersionRangeSpec(events: [.introduced("3.0")])])
        XCTAssertEqual(CVERecord.parseVersionExpression("= 1.4").versions, ["1.4"])
        XCTAssertEqual(CVERecord.parseVersionExpression("1.4").versions, ["1.4"])
        XCTAssertTrue(CVERecord.parseVersionExpression("1.4").ranges.isEmpty)
    }

    /// CVE-2026-1528 (OpenJS CNA, undici): both release lines in one
    /// `version` string. Read as one unbounded start, it matched every
    /// undici from 6.0 on, 7.30.1 included.
    func testOneStringWithARangePerReleaseLine() {
        let parsed = CVERecord.parseVersionExpression(">= 6.0.0 < 6.24.0; 7.0.0 < 7.24.0")
        XCTAssertEqual(parsed.ranges, [VersionRangeSpec(events: [.introduced("6.0.0"), .fixed("6.24.0")]),
                                       VersionRangeSpec(events: [.introduced("7.0.0"), .fixed("7.24.0")])])
        XCTAssertEqual(CVERecord.parseVersionExpression(">= 1.0 < 1.5 || >= 2.0 < 2.3").ranges.count, 2)
        XCTAssertEqual(CVERecord.unaffectedBoundaries("6.24.0: 7.24.0"), ["6.24.0", "7.24.0"])
        XCTAssertEqual(CVERecord.unaffectedBoundaries("1:2.36-9"), ["1:2.36-9"], "an epoch stays whole")
        XCTAssertTrue(CVERecord.parseVersionExpression("< see advisory").ranges.isEmpty, "prose is never a bound")

        let json = #"{"vendor": "undici", "product": "undici", "packageName": "undici", "collectionURL": "https://github.com/nodejs/undici/", "defaultStatus": "unaffected", "versions": [{"status": "affected", "version": ">= 6.0.0 < 6.24.0; 7.0.0 < 7.24.0"}, {"status": "unaffected", "version": "6.24.0: 7.24.0"}]}"#
        let raw = try? JSONDecoder().decode(CVERecord.Affected.self, from: Data(json.utf8))
        let affected = raw.flatMap { CVERecord.affectedPackage($0, source: .cna) }
        XCTAssertEqual(affected?.fixedVersions, ["6.24.0", "7.24.0"])
        XCTAssertFalse(affected?.affects(version: "7.30.1", scheme: .semver) ?? true)
        XCTAssertTrue(affected?.affects(version: "7.23.0", scheme: .semver) ?? false)
    }

    func testApacheLessThanOrEqualWithADPCVSSFallback() throws {
        let r = try Fixtures.record("CVE-2024-38476")
        XCTAssertEqual(r.summary.assigner, "apache")
        let a = try XCTUnwrap(r.affected.first)
        XCTAssertEqual(a.vendor, "Apache Software Foundation")
        XCTAssertEqual(a.product, "Apache HTTP Server")
        XCTAssertEqual(a.ranges, [VersionRangeSpec(events: [.introduced("2.4.0"), .lastAffected("2.4.59")])])
        XCTAssertEqual(a.fixedVersions, [])
        // The CNA scored nothing (its metrics are `other` only); CISA's ADP did.
        XCTAssertEqual(r.summary.cvssScore, 9.8)
        XCTAssertEqual(r.summary.severity, .critical)
        XCTAssertEqual(r.summary.ssvcExploitation, "none")
        XCTAssertEqual(r.summary.ssvcAutomatable, "yes")
    }

    func testPHPLessThanWithWildcardStartAndActiveExploitation() throws {
        let r = try Fixtures.record("CVE-2024-4577")
        let a = try XCTUnwrap(r.affected.first)
        XCTAssertEqual(a.product, "PHP")
        XCTAssertEqual(a.ranges, [
            VersionRangeSpec(events: [.introduced("8.1.0"), .fixed("8.1.29")]),
            VersionRangeSpec(events: [.introduced("8.2.0"), .fixed("8.2.20")]),
            VersionRangeSpec(events: [.introduced("8.3.0"), .fixed("8.3.8")]),
        ])
        XCTAssertEqual(a.fixedVersions, ["8.1.29", "8.2.20", "8.3.8"])
        XCTAssertEqual(r.summary.ssvcExploitation, "active")
        XCTAssertEqual(r.summary.severity, .critical)
        XCTAssertTrue(r.summary.references.contains { $0.contains("php.net") || $0.contains("github.com/php") })
    }

    func testKernelGitRangesAndUnaffectedBoundaries() throws {
        let r = try Fixtures.record("CVE-2024-26581")
        XCTAssertEqual(r.summary.assigner, "Linux")
        XCTAssertEqual(r.affected.count, 2)
        // First entry: commit ranges (never evaluated) beside stable-branch semver ranges.
        let mixed = r.affected[0]
        XCTAssertEqual(mixed.ranges.filter { $0.kind == .git }.count, 8)
        XCTAssertEqual(mixed.ranges.filter { $0.kind == .ecosystem }.count, 5)
        XCTAssertEqual(mixed.versions, ["cd66733932399475fe933cb3ec03e687ed401462"], "a bare commit is listed, not ranged")
        XCTAssertEqual(mixed.fixedVersions, ["5.4.269", "5.10.210", "5.15.149", "6.1.78", "6.5"], "commit hashes are not fixed versions")
        // Second entry: `status: unaffected` boundaries are the fixed versions; `0` is not one.
        let boundaries = r.affected[1]
        XCTAssertEqual(boundaries.versions, ["6.5"])
        XCTAssertEqual(boundaries.fixedVersions, ["5.4.269", "5.10.210", "5.15.149", "6.1.78", "6.6.17", "6.7.5", "6.8"])
        XCTAssertEqual(boundaries.ranges, [])
        XCTAssertTrue(r.hasFixSignal)
    }

    func testVulDBNoFixPicksHighestCVSSVersion() throws {
        let r = try Fixtures.record("CVE-2026-114381")
        XCTAssertEqual(r.summary.assigner, "VulDB")
        let a = try XCTUnwrap(r.affected.first)
        XCTAssertEqual(a.versions, ["1.0"])
        XCTAssertEqual(a.ranges, [])
        XCTAssertEqual(a.fixedVersions, [])
        XCTAssertNil(r.summary.solutions)
        XCTAssertFalse(r.hasFixSignal)
        XCTAssertTrue(r.summary.cvssVector?.hasPrefix("CVSS:4.0/") == true, "v4 wins over the v3.1/v3.0/v2 blocks beside it")
        XCTAssertNotNil(r.summary.cvssScore)
    }

    func testSolutionsAndPURL() throws {
        let r = try Fixtures.record("CVE-2026-94140")
        XCTAssertEqual(r.summary.assigner, "CPANSec")
        XCTAssertEqual(r.summary.solutions, "No fixed CPAN release is currently available.")
        let a = try XCTUnwrap(r.affected.first)
        XCTAssertEqual(a.package, "Rex")
        XCTAssertEqual(a.purl, "pkg:cpan/Rex")
        XCTAssertEqual(a.ecosystem, Ecosystem("cpan"))
        XCTAssertEqual(a.ranges, [VersionRangeSpec(events: [.introduced("0"), .lastAffected("1.16.1")])])
        XCTAssertNil(r.summary.cvssScore)
        XCTAssertNil(r.summary.severity)
        XCTAssertTrue(r.hasFixSignal, "a solutions text is a fix signal")
    }

    func testPlainAffectedVersionsWithPackageName() throws {
        let r = try Fixtures.record("CVE-2024-3094")
        let xz = try XCTUnwrap(r.affected.first { $0.vendor == nil && $0.package == "xz" })
        XCTAssertEqual(xz.package, "xz")
        XCTAssertEqual(xz.versions, ["5.6.0", "5.6.1"])
        XCTAssertEqual(xz.ranges, [])
        XCTAssertEqual(r.summary.cvssScore, 10.0)
        XCTAssertTrue(r.affected.count > 1, "the Red Hat product lines are kept as their own rows")
        XCTAssertTrue(r.affected.contains { $0.vendor == "Red Hat" })
    }

    func testRejectedRecord() throws {
        let r = try Fixtures.record("CVE-2026-16487")
        XCTAssertEqual(r.summary.state, "REJECTED")
        XCTAssertEqual(r.summary.assigner, "redhat")
        XCTAssertTrue(r.summary.summary.hasPrefix("Red Hat Product Security has determined"))
        XCTAssertEqual(r.affected, [])
        XCTAssertNil(r.summary.severity)
        XCTAssertFalse(r.hasFixSignal)
    }

    func testEcosystemHints() {
        XCTAssertEqual(CVERecord.ecosystemFor(purl: "pkg:npm/%40scope/name@1.0.0", collectionURL: nil), .npm)
        XCTAssertEqual(CVERecord.purlName("pkg:npm/%40scope/name@1.0.0"), "@scope/name")
        XCTAssertEqual(CVERecord.purlName("pkg:golang/github.com/foo/bar"), "github.com/foo/bar")
        XCTAssertEqual(CVERecord.ecosystemFor(purl: "pkg:cargo/serde", collectionURL: nil), .crates)
        XCTAssertEqual(CVERecord.ecosystemFor(purl: nil, collectionURL: "https://registry.npmjs.org"), .npm)
        XCTAssertEqual(CVERecord.ecosystemFor(purl: nil, collectionURL: "https://pypi.org"), .pypi)
        XCTAssertNil(CVERecord.ecosystemFor(purl: nil, collectionURL: "https://example.com"))
    }

    func testNotARecord() {
        XCTAssertThrowsError(try CVERecord.decode(Data("{}".utf8)))
        XCTAssertThrowsError(try CVERecord.decode(Data("404: Not Found".utf8)))
    }

    func testDates() {
        XCTAssertNotNil(CVEDate.parse("2026-10-21T21:15:17.882Z"))
        XCTAssertNotNil(CVEDate.parse("2024-03-29T16:51:12"))
        XCTAssertNotNil(CVEDate.parse("2024-03-29T16:51:12.000+02:00"))
        XCTAssertNil(CVEDate.parse("yesterday"))
        let d = CVEDate.parse("2026-10-21T21:15:17.882Z")!
        XCTAssertEqual(CVEDate.format(d), "2026-10-21T21:15:17.882Z")
    }
}

