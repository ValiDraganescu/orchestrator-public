import XCTest
@testable import OrchestratorSecurity

final class VersionRangeTests: XCTestCase {
    /// Asserts that `ordered` is strictly ascending under the scheme, and
    /// that the comparison is antisymmetric.
    private func assertAscending(_ ordered: [String], _ scheme: VersionScheme, file: StaticString = #filePath, line: UInt = #line) {
        for (a, b) in zip(ordered, ordered.dropFirst()) {
            XCTAssertEqual(VersionCompare.compare(a, b, scheme: scheme), .orderedAscending, "\(a) < \(b)", file: file, line: line)
            XCTAssertEqual(VersionCompare.compare(b, a, scheme: scheme), .orderedDescending, "\(b) > \(a)", file: file, line: line)
        }
        for v in ordered { XCTAssertEqual(VersionCompare.compare(v, v, scheme: scheme), .orderedSame, v, file: file, line: line) }
    }

    private func assertSame(_ a: String, _ b: String, _ scheme: VersionScheme, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(VersionCompare.compare(a, b, scheme: scheme), .orderedSame, "\(a) == \(b)", file: file, line: line)
    }

    // semver.org §11.4 example ordering, plus npm's `v` prefix and build metadata.
    func testSemverPrecedence() {
        assertAscending(["1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2", "1.0.0-beta.11",
                         "1.0.0-rc.1", "1.0.0", "2.0.0", "2.1.0", "2.1.1"], .semver)
        assertSame("1.0.0+20130313144700", "1.0.0", .semver)
        assertSame("v1.2.3", "1.2.3", .semver)
        assertSame("1.2", "1.2.0", .semver)
        assertAscending(["6.19.8", "6.21.0", "6.21.1", "7.0.0", "7.2.3"], .semver)
        // Packagist four-part and dotted pre-releases.
        assertAscending(["1.2.3.3", "1.2.3.4", "1.2.4"], .semver)
        assertAscending(["2.0.0.alpha1", "2.0.0"], .semver)
    }

    // go.dev/ref/mod#versions: pseudo-versions are pre-releases of the next
    // patch; `+incompatible` is build metadata.
    func testGoVersions() {
        assertAscending(["v0.0.0-20191109021931-daa7c04131f5", "v0.0.0", "v0.17.0", "v0.23.0", "v1.0.0-pre.0.20200101000000-abcdef123456",
                         "v1.0.0", "v1.0.1-0.20200201000000-abcdef123456", "v1.0.1", "v1.21.9", "v1.22.0-0", "v1.22.0", "v1.22.2"], .go)
        assertSame("v2.0.0+incompatible", "2.0.0", .go)
        assertAscending(["1.21", "1.21.9", "1.22"], .go)
    }

    // PEP 440 §"Summary of permitted suffixes and relative ordering" example.
    func testPEP440Ordering() {
        assertAscending(["1.0.dev456", "1.0a1", "1.0a2.dev456", "1.0a12.dev456", "1.0a12", "1.0b1.dev456", "1.0b2", "1.0b2.post345.dev456",
                         "1.0b2.post345", "1.0rc1.dev456", "1.0rc1", "1.0", "1.0+abc.5", "1.0+abc.7", "1.0+5", "1.0.post456.dev34",
                         "1.0.post456", "1.1.dev1"], .pep440)
        assertAscending(["1!0.5", "1!1.0"], .pep440)
        assertAscending(["0.9", "1!0.1"], .pep440)      // epoch dominates
        assertSame("1.0", "1.0.0", .pep440)
        assertSame("1.0alpha1", "1.0a1", .pep440)
        assertSame("1.0-1", "1.0.post1", .pep440)
        assertSame("v1.0", "1.0", .pep440)
        assertAscending(["2.31.0", "2.32.3", "2.32.4"], .pep440)
    }

    // rubygems.org "Prerelease versions" + Gem::Version docs: 1.0.a < 1.0,
    // segments compare numerically.
    func testRubyGemsOrdering() {
        assertAscending(["1.0.a", "1.0.a.2", "1.0.b1", "1.0.rc1", "1.0", "1.0.1", "1.1", "1.10", "2.0.0.pre", "2.0.0"], .rubyGems)
        assertSame("1.0", "1.0.0", .rubyGems)
        assertSame("1.0-beta", "1.0.pre.beta", .rubyGems)
        assertAscending(["3.2.0", "3.2.1"], .rubyGems)
    }

    // deb-version(7) examples: `~` sorts before the empty string, letters
    // before digits-in-non-digit-runs, epoch dominates, revision last.
    func testDebianOrdering() {
        // `1-1~deb12u1` is a security rebuild *below* `1-1` (tilde), `1-1+deb12u1` a stable update above it.
        assertAscending(["1.0~rc1", "1.0", "1.0-1~deb12u1", "1.0-1", "1.0-1+deb12u1", "1.0-2", "1.0a", "1.1", "1.10", "1:0.9"], .debian)
        assertAscending(["3.0.11-1~deb12u1", "3.0.11-1~deb12u2", "3.0.13-1~deb12u1", "3.0.13-1", "3.1.5-1"], .debian)
        assertAscending(["2.30-1ubuntu1", "2.30-1ubuntu2", "2.30-2"], .debian)
        assertSame("1.0", "1.00", .debian)
        assertAscending(["1.0~~", "1.0~", "1.0", "1.0a"], .debian)
    }

    // apk-tools version.c tests: suffix order alpha < beta < pre < rc <
    // (none) < cvs < svn < git < hg < p; `-rN` is the package revision.
    func testAlpineOrdering() {
        assertAscending(["1.0_alpha1", "1.0_beta1", "1.0_pre1", "1.0_rc1", "1.0", "1.0_cvs", "1.0_p1", "1.0a", "1.0a_p1", "1.0.1"], .alpine)
        assertAscending(["3.1.4-r0", "3.1.4-r1", "3.1.5-r0"], .alpine)
        assertAscending(["1.2.3_rc1", "1.2.3_rc2", "1.2.3"], .alpine)
    }

    // Nix store paths, Homebrew revisions and image tags.
    func testGenericOrdering() {
        assertAscending(["3.5.1", "3.5.2", "3.6.0", "3.10.0"], .generic)
        assertAscending(["5.8.1", "5.8.2"], .generic)
        assertAscending(["1.0rc1", "1.0", "1.0p1"], .generic)
        assertAscending(["1.0", "1.0_1"], .generic)   // Homebrew revision
        assertAscending(["17", "18", "18.1"], .generic)
        assertSame("v1.2", "1.2.0", .generic)
        assertAscending(["2024.1", "2024.2", "2025.1"], .generic)
    }

    func testSchemeByEcosystem() {
        XCTAssertEqual(Ecosystem.npm.versionScheme, .semver)
        XCTAssertEqual(Ecosystem.go.versionScheme, .go)
        XCTAssertEqual(Ecosystem.pypi.versionScheme, .pep440)
        XCTAssertEqual(Ecosystem("Debian:12").versionScheme, .debian)
        XCTAssertEqual(Ecosystem("Ubuntu:24.04:LTS").versionScheme, .debian)
        XCTAssertEqual(Ecosystem("Alpine:v3.20").versionScheme, .alpine)
        XCTAssertEqual(Ecosystem.nix.versionScheme, .generic)
        XCTAssertEqual(Ecosystem.dockerImage.versionScheme, .generic)
    }

    // MARK: OSV range semantics (ossf.github.io/osv-schema, "Evaluation").

    func testIntroducedFixedInterval() {
        let r = VersionRangeSpec(events: [.introduced("4.5.0"), .fixed("5.28.5")])
        XCTAssertFalse(r.contains("4.4.9", scheme: .semver))
        XCTAssertTrue(r.contains("4.5.0", scheme: .semver))      // introduced is inclusive
        XCTAssertTrue(r.contains("5.28.4", scheme: .semver))
        XCTAssertFalse(r.contains("5.28.5", scheme: .semver))    // fixed is exclusive
        XCTAssertFalse(r.contains("6.0.0", scheme: .semver))
    }

    func testZeroMeansBeginningAndLastAffectedIsInclusive() {
        let r = VersionRangeSpec(events: [.introduced("0"), .lastAffected("2.4.0")])
        XCTAssertTrue(r.contains("0.0.1", scheme: .semver))
        XCTAssertTrue(r.contains("2.4.0", scheme: .semver))
        XCTAssertFalse(r.contains("2.4.1", scheme: .semver))
    }

    func testMultipleIntervalsInOneRangeOutOfOrder() {
        // The Go stdlib shape: [0, 1.21.9) ∪ [1.22.0-0, 1.22.2), listed unsorted.
        let r = VersionRangeSpec(events: [.fixed("1.22.2"), .introduced("1.22.0-0"), .fixed("1.21.9"), .introduced("0")])
        XCTAssertTrue(r.contains("1.21.8", scheme: .go))
        XCTAssertFalse(r.contains("1.21.9", scheme: .go))
        XCTAssertFalse(r.contains("1.21.10", scheme: .go))
        XCTAssertTrue(r.contains("1.22.0", scheme: .go))
        XCTAssertTrue(r.contains("1.22.1", scheme: .go))
        XCTAssertFalse(r.contains("1.22.2", scheme: .go))
    }

    func testIntroducedWithoutFixedIsOpenEnded() {
        let r = VersionRangeSpec(events: [.introduced("1.0.0")])
        XCTAssertTrue(r.contains("99.0.0", scheme: .semver))
        XCTAssertFalse(r.contains("0.9.0", scheme: .semver))
    }

    func testLimitEndsTheRange() {
        let r = VersionRangeSpec(events: [.introduced("0"), .limit("3.0.0")])
        XCTAssertTrue(r.contains("2.9.9", scheme: .semver))
        XCTAssertFalse(r.contains("3.0.0", scheme: .semver))
    }

    func testIntroducedAndFixedAtTheSameVersionLeavesItUnaffected() {
        let r = VersionRangeSpec(events: [.introduced("1.0.0"), .fixed("1.0.0")])
        XCTAssertFalse(r.contains("1.0.0", scheme: .semver))
    }

    func testGitRangesNeverMatchByVersion() {
        let r = VersionRangeSpec(kind: .git, events: [.introduced("0"), .fixed("deadbeef")])
        XCTAssertFalse(r.isEvaluable)
        XCTAssertFalse(r.contains("1.0.0", scheme: .semver))
        let a = AffectedPackage(ecosystem: .npm, package: "x", ranges: [r], source: .cna)
        XCTAssertFalse(a.hasUsableRange)
    }

    func testAffectedPackageHelpers() {
        let a = AffectedPackage(ecosystem: .npm, package: "undici", versions: ["3.0.0"],
                                ranges: [VersionRangeSpec(events: [.introduced("6.0.0"), .fixed("6.21.1")]),
                                         VersionRangeSpec(events: [.introduced("7.0.0"), .fixed("7.2.3")])],
                                fixedVersions: ["6.21.1", "7.2.3"], source: .osv)
        XCTAssertTrue(a.hasUsableRange)
        XCTAssertTrue(a.affects(version: "6.19.8", scheme: .semver))
        XCTAssertTrue(a.affects(version: "3.0.0", scheme: .semver))     // explicit version list
        XCTAssertFalse(a.affects(version: "6.21.1", scheme: .semver))
        XCTAssertEqual(a.lowestFixed(above: "6.19.8", scheme: .semver), "6.21.1")
        XCTAssertEqual(a.lowestFixed(above: "7.0.0", scheme: .semver), "7.2.3")
        XCTAssertNil(a.lowestFixed(above: "7.2.3", scheme: .semver))
    }

    func testDebianRangeWithTildeFix() {
        let r = VersionRangeSpec(events: [.introduced("0"), .fixed("3.0.13-1~deb12u1")])
        XCTAssertTrue(r.contains("3.0.11-1~deb12u1", scheme: .debian))
        XCTAssertFalse(r.contains("3.0.13-1~deb12u1", scheme: .debian))
        XCTAssertFalse(r.contains("3.0.13-1", scheme: .debian))
    }
}
