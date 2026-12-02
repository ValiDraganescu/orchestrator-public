import XCTest
@testable import OrchestratorSecurity

/// The false positives the first live run on this Mac produced (2026-10-22),
/// each from a real record in the CVE List.
final class MatcherFalsePositiveTests: XCTestCase {
    let scope = InventoryScope.checkout(projectID: UUID(), checkoutPath: "/repo")

    func item(_ eco: Ecosystem, _ name: String, _ version: String) -> InventoryItem {
        InventoryItem(scope: scope, source: "pnpm-lock.yaml", ecosystem: eco, name: name, version: version)
    }

    func cve(_ id: String) -> CVESummary { CVESummary(id: id, publishedAt: Date()) }

    func range(fixed: String) -> VersionRangeSpec { VersionRangeSpec(events: [.introduced("0"), .fixed(fixed)]) }

    /// CVE-2018-7602 (KEV, Drupal "core" < 7.59) matched `@aws-sdk/core`,
    /// `@babel/core`, `@smithy/core`, `@rspack/core`, `@emnapi/core` and rang the phone.
    func testBareProductNeverMatchesAScopedPackage() {
        let drupal = AffectedPackage(vendor: "Drupal", product: "core", ranges: [range(fixed: "7.59")], fixedVersions: ["7.59"], source: .cna)
        let inventory = ["@aws-sdk/core", "@babel/core", "@smithy/core", "@rspack/core", "@emnapi/core"].map { item(.npm, $0, "3.0.0") }
        XCTAssertTrue(Matcher.fastPathFindings(cve: cve("CVE-2018-7602"), affected: [drupal], inventory: inventory).isEmpty)
    }

    /// A bare product that does name the package exactly is only possible:
    /// the record never said which ecosystem it means.
    func testBareProductMatchIsOnlyPossible() {
        let vite = AffectedPackage(vendor: "vitejs", product: "vite", ranges: [range(fixed: "6.0.13")], fixedVersions: ["6.0.13"], source: .cna)
        let findings = Matcher.fastPathFindings(cve: cve("CVE-2025-31125"), affected: [vite],
                                                inventory: [item(.npm, "vite", "6.0.3"), item(.npm, "@tailwindcss/vite", "4.3.3")])
        XCTAssertEqual(findings.map(\.package), ["vite"], "@tailwindcss/vite is another package")
        XCTAssertEqual(findings.first?.possible, true)
    }

    /// GitHub's CNA names the repo (`vitejs/vite`): never a scoped npm name.
    func testRepoLastComponentSkipsScopedNames() {
        let gh = AffectedPackage(ecosystem: Ecosystem("https://github.com"), package: "vitejs/vite",
                                 ranges: [range(fixed: "6.0.13")], fixedVersions: ["6.0.13"], source: .cna)
        let findings = Matcher.fastPathFindings(cve: cve("CVE-2025-31125"), affected: [gh],
                                                inventory: [item(.npm, "vite", "6.0.3"), item(.npm, "@tailwindcss/vite", "4.3.3")])
        XCTAssertFalse(findings.map(\.package).contains("@tailwindcss/vite"))
    }

    /// CVE-2023-4911 (glibc < 2.39 upstream) flagged Debian's patched
    /// 2.36-9+deb12u14: distro packages are OSV-only.
    func testUpstreamRangesNeverJudgeDistroPackages() {
        let glibc = AffectedPackage(vendor: "GNU", product: "glibc", ranges: [range(fixed: "2.39")], fixedVersions: ["2.39"], source: .cna)
        let distro = [item(Ecosystem("Debian:12"), "glibc", "2.36-9+deb12u14"), item(Ecosystem("Alpine:v3.20"), "glibc", "2.36-r0"),
                      item(Ecosystem("Ubuntu:22.04:LTS"), "glibc", "2.35-0ubuntu3.13")]
        XCTAssertTrue(Matcher.fastPathFindings(cve: cve("CVE-2023-4911"), affected: [glibc], inventory: distro).isEmpty)
    }

    /// CVE-2023-28434 matched `minio/minio:latest` as if `latest` were a version.
    func testUnversionedImageTagIsOnlyPossible() {
        let minio = AffectedPackage(package: "minio/minio", ranges: [range(fixed: "RELEASE.2023-03-20T20-16-18Z")], source: .cna)
        let image = InventoryItem(scope: scope, source: "Dockerfile", ecosystem: .dockerImage, name: "minio/minio", version: "latest")
        let findings = Matcher.fastPathFindings(cve: cve("CVE-2023-28434"), affected: [minio], inventory: [image])
        XCTAssertEqual(findings.count, 1)
        XCTAssertEqual(findings.first?.possible, true)
    }

    func testDistroNoFixAndOldNewsDoNotInterrupt() {
        let s = SecuritySettings()
        let distro = Finding(scope: scope, vulnID: "DEBIAN-CVE-2011-3374", cveID: "CVE-2011-3374", ecosystem: Ecosystem("Debian:12"),
                             package: "apt", installed: "2.6.1", source: "docker image x")
        XCTAssertEqual(SecurityAlerts.level(finding: distro, cve: CVESummary(id: "CVE-2011-3374", severity: .high), settings: s), .badge)
        let old = Finding(scope: scope, vulnID: "CVE-2020-1", cveID: "CVE-2020-1", ecosystem: .npm, package: "a", installed: "1.0.0", source: "lock")
        XCTAssertTrue(SecurityAlerts.isOldNews(finding: old, cve: CVESummary(id: "CVE-2020-1", publishedAt: Date(timeIntervalSince1970: 1_600_000_000))))
        XCTAssertFalse(SecurityAlerts.isOldNews(finding: old, cve: CVESummary(id: "CVE-2020-1", publishedAt: Date(timeIntervalSince1970: 1_600_000_000), kevAddedAt: Date())),
                       "KEV is never old news")
        XCTAssertFalse(SecurityAlerts.isOldNews(finding: old, cve: CVESummary(id: "CVE-2020-1", publishedAt: Date())))
    }

    /// Nix `perl 5.42.3` took Debian's OSV fix `5.42.3-1` for the same CVE.
    func testNixIgnoresOtherEcosystemsEntries() {
        let debian = AffectedPackage(ecosystem: Ecosystem("Debian:13"), package: "perl", ranges: [range(fixed: "5.42.3-1")],
                                     fixedVersions: ["5.42.3-1"], source: .osv)
        let cna = AffectedPackage(vendor: "perl", product: "perl", versions: ["5.42.3"], source: .cna)
        let nix = InventoryItem(scope: .thisMac, source: "nix profile", ecosystem: .nix, name: "perl", version: "5.42.3")
        let findings = Matcher.fastPathFindings(cve: cve("CVE-2026-9538"), affected: [debian, cna], inventory: [nix])
        XCTAssertTrue(findings.allSatisfy { $0.fixed != "5.42.3-1" })
        XCTAssertTrue(Matcher.fastPathFindings(cve: cve("CVE-2026-9538"), affected: [debian], inventory: [nix]).isEmpty)
    }
    // MARK: bookings_api, 2026-10-30

    func ghsa(_ name: String, _ introduced: String, fixed: String) -> AffectedPackage {
        AffectedPackage(ecosystem: .npm, package: name, purl: "pkg:npm/\(name)",
                        ranges: [VersionRangeSpec(events: [.introduced(introduced), .fixed(fixed)])], fixedVersions: [fixed], source: .ghsa)
    }

    /// CVE-2026-14257: the CNA says "through 5.0.7" for every line, GHSA
    /// fixes each line (1.1.17, 2.1.3, 3.0.3, 5.0.8). 1.1.21 and 2.1.7 are
    /// fixed; the CNA range used to flag them with the next line's fix.
    func testEcosystemRangesWinOverTheCNAsOneRange() {
        let cna = AffectedPackage(ecosystem: .npm, package: "brace-expansion", vendor: "juliangruber", product: "brace-expansion",
                                  ranges: [VersionRangeSpec(events: [.introduced("0"), .lastAffected("5.0.7")])], source: .cna)
        let lines = [ghsa("brace-expansion", "0", fixed: "1.1.17"), ghsa("brace-expansion", "2.0.0", fixed: "2.1.3"),
                     ghsa("brace-expansion", "3.0.0", fixed: "3.0.3"), ghsa("brace-expansion", "4.0.0", fixed: "5.0.8")]
        let inv = ["1.1.21", "2.1.7", "1.1.12", "2.0.2"].map { item(.npm, "brace-expansion", $0) }
        let findings = Matcher.fastPathFindings(cve: cve("CVE-2026-14257"), affected: [cna] + lines, inventory: inv)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: findings.map { ($0.installed, $0.fixed) }),
                       ["1.1.12": "1.1.17", "2.0.2": "2.1.3"], "each one's own line's fix; the fixed versions are clean")
        // The CNA alone (no ecosystem ranges yet) still decides.
        XCTAssertEqual(Matcher.fastPathFindings(cve: cve("CVE-2026-14257"), affected: [cna], inventory: inv).count, 4)
    }

    /// CVE-2026-41907 (uuid): a product-only CNA range < 14.0.0 beside GHSA's
    /// per-line ranges; 11.1.1 is GHSA's own fix for the 11.x line.
    func testProductOnlyCNARangeYieldsToGHSA() {
        let cna = AffectedPackage(vendor: "uuidjs", product: "uuid", ranges: [range(fixed: "14.0.0")], fixedVersions: ["14.0.0"], source: .cna)
        let lines = [ghsa("uuid", "0", fixed: "11.1.1"), ghsa("uuid", "12.0.0", fixed: "12.0.1"), ghsa("uuid", "13.0.0", fixed: "13.0.1")]
        XCTAssertTrue(Matcher.fastPathFindings(cve: cve("CVE-2026-41907"), affected: [cna] + lines, inventory: [item(.npm, "uuid", "11.1.1")]).isEmpty)
        XCTAssertEqual(Matcher.fastPathFindings(cve: cve("CVE-2026-41907"), affected: [cna] + lines, inventory: [item(.npm, "uuid", "8.3.2")]).first?.fixed, "11.1.1")
    }

    /// CVE-2026-118764 (minimatch, CNA < 11.0.1, no GHSA yet): 3.1.5 is a
    /// possible match, and possible never offers 11.0.1 across major lines.
    func testPossibleMatchNeverOffersAnotherMajorLine() {
        let cna = AffectedPackage(vendor: "isaacs", product: "minimatch", ranges: [range(fixed: "11.0.1")], fixedVersions: ["11.0.1"], source: .cna)
        let findings = Matcher.fastPathFindings(cve: cve("CVE-2026-118764"), affected: [cna],
                                                inventory: [item(.npm, "minimatch", "3.1.5"), item(.npm, "minimatch", "11.0.0")])
        let old = findings.first { $0.installed == "3.1.5" }
        XCTAssertEqual(old?.possible, true)
        XCTAssertNil(old?.fixed)
        XCTAssertEqual(findings.first { $0.installed == "11.0.0" }?.fixed, "11.0.1", "the same line keeps its fix")
    }

    /// openssl 3.5.7-1~deb13u2 left postgres:18 but valkey:8 still has it:
    /// the finding stays and names valkey's compose file.
    func testAFindingNamesAFileThatStillHasTheVersion() {
        let deb = Ecosystem("Debian:13")
        var f = Finding(scope: scope, vulnID: "DEBIAN-CVE-2026-1", cveID: "CVE-2026-1", ecosystem: deb, package: "openssl",
                        installed: "3.5.7-1~deb13u2", source: "local/postgres/compose.yml", depPath: "services.postgres.image › libssl3t64")
        f.status = .open
        let inv = [InventoryItem(scope: scope, source: "local/postgres/compose.yml", ecosystem: deb, name: "openssl", version: "3.5.7-1~deb13u3"),
                   InventoryItem(scope: scope, source: "local/valkey/compose.yml", ecosystem: deb, name: "openssl", version: "3.5.7-1~deb13u2",
                                 depPath: "services.valkey.image › libssl3t64")]
        let out = Matcher.closing(previous: [f], inventory: inv, scope: scope).first
        XCTAssertEqual(out?.status, .open)
        XCTAssertEqual(out?.source, "local/valkey/compose.yml")
        XCTAssertEqual(out?.depPath, "services.valkey.image › libssl3t64")
    }
}

