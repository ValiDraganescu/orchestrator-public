import XCTest
@testable import OrchestratorSecurity

final class MatcherTests: XCTestCase {
    let project = UUID()
    lazy var main = InventoryScope.checkout(projectID: project, checkoutPath: "/repo")
    lazy var worktree = InventoryScope.checkout(projectID: project, checkoutPath: "/repo-worktrees/wt")
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func item(_ eco: Ecosystem, _ name: String, _ version: String, scope: InventoryScope? = nil, source: String = "lock",
              direct: Bool = false, depPath: String? = nil) -> InventoryItem {
        InventoryItem(scope: scope ?? main, source: source, ecosystem: eco, name: name, version: version, direct: direct, depPath: depPath)
    }

    // MARK: OSV path

    func testOSVPathUndici() throws {
        let vuln = try MatchingFixtures.vuln("GHSA-c76h-2ccp-4975")
        let undici = item(.npm, "undici", "6.19.8", source: "pnpm-lock.yaml", depPath: "next › undici")
        let findings = Matcher.osvFindings(for: undici, vulns: [vuln], now: now)
        XCTAssertEqual(findings.count, 1)
        let f = try XCTUnwrap(findings.first)
        XCTAssertEqual(f.vulnID, "GHSA-c76h-2ccp-4975")
        XCTAssertEqual(f.cveID, "CVE-2025-22150")
        XCTAssertEqual(f.fixed, "6.21.1")               // the lowest fixed above 6.19.8, not 5.28.5 or 7.2.3
        XCTAssertEqual(f.fixSource, .ghsa)
        XCTAssertFalse(f.possible)
        XCTAssertEqual(f.depPath, "next › undici")
        XCTAssertEqual(f.source, "pnpm-lock.yaml")
        XCTAssertEqual(f.scope, main)
        XCTAssertEqual(f.firstSeenAt, now)
        // A clean version of the same package produces nothing.
        XCTAssertTrue(Matcher.osvFindings(for: item(.npm, "undici", "6.21.1"), vulns: [vuln]).isEmpty)
        // Another package in the same advisory list is ignored.
        XCTAssertTrue(Matcher.osvFindings(for: item(.npm, "express", "4.0.0"), vulns: [vuln]).isEmpty)
    }

    func testOSVPathGoStdlibAndDebian() throws {
        let go = try MatchingFixtures.vuln("GO-2024-2687")
        let stdlib = Matcher.osvFindings(for: item(.go, "stdlib", "1.22.1", source: "go.mod"), vulns: [go])
        XCTAssertEqual(stdlib.first?.fixed, "1.22.2")
        XCTAssertEqual(stdlib.first?.fixSource, .osv)
        XCTAssertTrue(Matcher.osvFindings(for: item(.go, "stdlib", "1.22.2"), vulns: [go]).isEmpty)
        XCTAssertEqual(Matcher.osvFindings(for: item(.go, "golang.org/x/net", "v0.17.0"), vulns: [go]).first?.fixed, "0.23.0")

        let deb = try MatchingFixtures.vuln("DEBIAN-CVE-2024-0727")
        let openssl = item(Ecosystem("Debian:12"), "openssl", "3.0.11-1~deb12u1", source: "Dockerfile", depPath: "Dockerfile › FROM postgres:16")
        let f = Matcher.osvFindings(for: openssl, vulns: [deb]).first
        XCTAssertEqual(f?.fixed, "3.0.13-1~deb12u1")
        XCTAssertEqual(f?.cveID, "CVE-2024-0727")
        // Debian:13 rows don't pick up the bookworm entry's fix.
        let trixie = item(Ecosystem("Debian:13"), "openssl", "3.1.4-1")
        XCTAssertEqual(Matcher.osvFindings(for: trixie, vulns: [deb]).first?.fixed, "3.1.5-1")
    }

    func testOSVPathPyPINormalizesNames() throws {
        let v = try MatchingFixtures.vuln("GHSA-9hjg-9r4m-mvj7")
        XCTAssertEqual(Matcher.osvFindings(for: item(.pypi, "Requests", "2.31.0"), vulns: [v]).count, 1)
        XCTAssertTrue(Matcher.osvFindings(for: item(.pypi, "requests", "2.32.4"), vulns: [v]).isEmpty)
    }

    // MARK: Fast path

    func cve(_ id: String = "CVE-2026-1", solutions: String? = nil, state: String = "PUBLISHED") -> CVESummary {
        CVESummary(id: id, state: state, title: "Test", summary: "A bug", solutions: solutions)
    }

    func testFastPathByPackageNameWithCollectionURLHint() {
        let affected = [AffectedPackage(ecosystem: Ecosystem("https://registry.npmjs.org"), package: "undici",
                                        ranges: [VersionRangeSpec(events: [.introduced("6.0.0"), .fixed("6.21.1")])],
                                        fixedVersions: ["6.21.1"], source: .cna)]
        let inventory = [item(.npm, "undici", "6.19.8"), item(.npm, "undici", "6.21.1"),
                         item(.pypi, "undici", "6.19.8"), item(.npm, "undici", "6.19.8", scope: worktree)]
        let findings = Matcher.fastPathFindings(cve: cve(), affected: affected, inventory: inventory, now: now)
        XCTAssertEqual(findings.count, 2, "main + worktree, not the fixed one or the PyPI namesake")
        XCTAssertEqual(Set(findings.map(\.scope)), [main, worktree])
        XCTAssertEqual(findings.first?.fixed, "6.21.1")
        XCTAssertEqual(findings.first?.fixSource, .cnaRange)
        XCTAssertEqual(findings.first?.vulnID, "CVE-2026-1")
        XCTAssertEqual(findings.first?.cveID, "CVE-2026-1")
        XCTAssertFalse(findings.first!.possible)
    }

    func testFastPathByPURL() {
        let affected = [AffectedPackage(purl: "pkg:golang/golang.org/x/net@0.17.0",
                                        ranges: [VersionRangeSpec(events: [.introduced("0"), .fixed("0.23.0")])], source: .cna)]
        let hit = Matcher.fastPathFindings(cve: cve(), affected: affected, inventory: [item(.go, "golang.org/x/net", "v0.17.0")])
        XCTAssertEqual(hit.count, 1)
        XCTAssertEqual(hit.first?.fixed, "0.23.0")
        let scoped = [AffectedPackage(purl: "pkg:npm/%40babel/traverse", ranges: [VersionRangeSpec(events: [.introduced("0"), .fixed("7.23.2")])], source: .cna)]
        XCTAssertEqual(Matcher.fastPathFindings(cve: cve(), affected: scoped, inventory: [item(.npm, "@babel/traverse", "7.20.0")]).count, 1)
    }

    func testFastPathByProductNameAndSwiftRepoURL() {
        let affected = [AffectedPackage(vendor: "apple", product: "swift-nio",
                                        ranges: [VersionRangeSpec(events: [.introduced("0"), .fixed("2.42.0")])], source: .cna)]
        let nio = item(.swiftURL, "https://github.com/apple/swift-nio.git", "2.41.0", source: "Package.resolved")
        XCTAssertEqual(Matcher.fastPathFindings(cve: cve(), affected: affected, inventory: [nio]).first?.fixed, "2.42.0")
        // GitHub CNA style: packageName owner/repo + github.com collection URL.
        let gh = [AffectedPackage(ecosystem: Ecosystem("https://github.com/apple/swift-nio"), package: "apple/swift-nio",
                                  ranges: [VersionRangeSpec(events: [.introduced("0"), .fixed("2.42.0")])], source: .cna)]
        XCTAssertEqual(Matcher.fastPathFindings(cve: cve(), affected: gh, inventory: [nio]).count, 1)
    }

    func testFastPathNameMatchWithoutRangeIsPossible() {
        let affected = [AffectedPackage(product: "undici", ranges: [VersionRangeSpec(kind: .git, events: [.introduced("0"), .fixed("abc")])], source: .cna)]
        let f = Matcher.fastPathFindings(cve: cve(), affected: affected, inventory: [item(.npm, "undici", "6.19.8")])
        XCTAssertEqual(f.count, 1)
        XCTAssertTrue(f.first!.possible)
        XCTAssertNil(f.first?.fixed)
        XCTAssertEqual(f.first?.fixSource, FixSource.none)
        XCTAssertTrue(f.first!.noFix)
    }

    func testFastPathExplicitVersionList() {
        let affected = [AffectedPackage(ecosystem: .pypi, package: "requests", versions: ["2.31.0", "2.32.0"], source: .cna)]
        XCTAssertEqual(Matcher.fastPathFindings(cve: cve(), affected: affected, inventory: [item(.pypi, "requests", "2.31.0")]).count, 1)
        XCTAssertTrue(Matcher.fastPathFindings(cve: cve(), affected: affected, inventory: [item(.pypi, "requests", "2.32.4")]).isEmpty)
    }

    func testRejectedRecordsAndNoNameMatchProduceNothing() {
        let affected = [AffectedPackage(ecosystem: .npm, package: "undici", ranges: [VersionRangeSpec(events: [.introduced("0")])], source: .cna)]
        XCTAssertTrue(Matcher.fastPathFindings(cve: cve(state: "REJECTED"), affected: affected, inventory: [item(.npm, "undici", "1.0.0")]).isEmpty)
        XCTAssertTrue(Matcher.fastPathFindings(cve: cve(), affected: affected, inventory: [item(.npm, "express", "1.0.0")]).isEmpty)
    }

    func testEcosystemHints() {
        XCTAssertEqual(Matcher.ecosystemHint(collectionURL: "https://registry.npmjs.org"), .npm)
        XCTAssertEqual(Matcher.ecosystemHint(collectionURL: "https://pypi.org/"), .pypi)
        XCTAssertEqual(Matcher.ecosystemHint(collectionURL: "https://crates.io"), .crates)
        XCTAssertEqual(Matcher.ecosystemHint(collectionURL: "https://rubygems.org"), .rubyGems)
        XCTAssertEqual(Matcher.ecosystemHint(collectionURL: "https://packagist.org"), .packagist)
        XCTAssertEqual(Matcher.ecosystemHint(collectionURL: "https://pkg.go.dev"), .go)
        XCTAssertEqual(Matcher.ecosystemHint(collectionURL: "https://proxy.golang.org"), .go)
        XCTAssertEqual(Matcher.ecosystemHint(collectionURL: "https://github.com/apple/swift-nio"), .swiftURL)
        XCTAssertNil(Matcher.ecosystemHint(collectionURL: "https://example.com"))
    }

    func testPackageURLParsing() throws {
        let p = try XCTUnwrap(PackageURL("pkg:npm/%40babel/traverse@7.20.0"))
        XCTAssertEqual(p.type, "npm")
        XCTAssertEqual(p.namespace, "@babel")
        XCTAssertEqual(p.name, "traverse")
        XCTAssertEqual(p.version, "7.20.0")
        XCTAssertEqual(p.packageName, "@babel/traverse")
        XCTAssertEqual(p.ecosystem, .npm)
        let deb = try XCTUnwrap(PackageURL("pkg:deb/debian/openssl?arch=source&distro=bookworm"))
        XCTAssertEqual(deb.qualifiers["distro"], "bookworm")
        XCTAssertEqual(deb.ecosystem?.family, "Debian")
        XCTAssertEqual(deb.packageName, "openssl")
        let swift = try XCTUnwrap(PackageURL("pkg:swift/github.com/apple/swift-nio@2.41.0"))
        XCTAssertEqual(swift.packageName, "https://github.com/apple/swift-nio")
        XCTAssertEqual(PackageURL("pkg:golang/golang.org/x/net")?.packageName, "golang.org/x/net")
        XCTAssertEqual(PackageURL("pkg:gem/rails")?.ecosystem, .rubyGems)
        XCTAssertNil(PackageURL("npm/undici"))
        XCTAssertNil(PackageURL("pkg:npm"))
    }

    // MARK: Fix source precedence

    func range(_ fixed: String, source: AffectedPackage.Source) -> AffectedPackage {
        AffectedPackage(ecosystem: .npm, package: "p", ranges: [VersionRangeSpec(events: [.introduced("0"), .fixed(fixed)])],
                        fixedVersions: [fixed], source: source)
    }

    func testFixSourcePrecedence() {
        let report = FieldReport(cveID: "CVE-1", structured: FieldReport.Structured(fix: FieldReport.Fix(versions: ["9.9.9"])), text: "")
        let all = [range("1.3.0", source: .cna), range("1.2.0", source: .ghsa), range("1.1.0", source: .osv)]
        XCTAssertEqual(Matcher.resolveFix(installed: "1.0.0", scheme: .semver, affected: all, solutions: "upgrade", fieldReport: report),
                       Matcher.FixResolution(fixed: "1.1.0", source: .osv, solutionsText: nil, fieldReportVersions: ["9.9.9"]))
        XCTAssertEqual(Matcher.resolveFix(installed: "1.0.0", scheme: .semver, affected: Array(all.prefix(2))).source, .ghsa)
        XCTAssertEqual(Matcher.resolveFix(installed: "1.0.0", scheme: .semver, affected: [all[0]]).source, .cnaRange)
        XCTAssertEqual(Matcher.resolveFix(installed: "1.0.0", scheme: .semver, affected: [all[0]]).fixed, "1.3.0")
        // OSV's fix below the installed version falls through to the next source.
        XCTAssertEqual(Matcher.resolveFix(installed: "1.1.5", scheme: .semver, affected: all).fixed, "1.2.0")
        XCTAssertEqual(Matcher.resolveFix(installed: "1.1.5", scheme: .semver, affected: all).source, .ghsa)

        let text = Matcher.resolveFix(installed: "1.0.0", scheme: .semver, affected: [], solutions: "Set X=0", fieldReport: report)
        XCTAssertEqual(text, Matcher.FixResolution(fixed: nil, source: .cnaSolutions, solutionsText: "Set X=0", fieldReportVersions: ["9.9.9"]))
        let hint = Matcher.resolveFix(installed: "1.0.0", scheme: .semver, affected: [], fieldReport: report)
        XCTAssertEqual(hint.source, .fieldReport)
        XCTAssertNil(hint.fixed, "a field report never sets fixed")
        XCTAssertEqual(hint.fieldReportVersions, ["9.9.9"])
        XCTAssertEqual(Matcher.resolveFix(installed: "1.0.0", scheme: .semver, affected: []), Matcher.FixResolution(fixed: nil, source: .none, solutionsText: nil, fieldReportVersions: []))
    }

    func testFastPathUsesCNASolutionsTextWhenNoRangeStatesAFix() {
        let affected = [AffectedPackage(ecosystem: .npm, package: "undici", ranges: [VersionRangeSpec(events: [.introduced("6.0.0")])], source: .cna)]
        let f = Matcher.fastPathFindings(cve: cve(solutions: "Upgrade to 6.21.1"), affected: affected, inventory: [item(.npm, "undici", "6.19.8")])
        XCTAssertEqual(f.first?.fixSource, .cnaSolutions)
        XCTAssertNil(f.first?.fixed)
        XCTAssertTrue(f.first!.noFix)
    }

    // MARK: Merge

    func testMergePrefersOSVForTheSameCVEAndRow() {
        let osv = Finding(scope: main, vulnID: "GHSA-1", cveID: "CVE-1", ecosystem: .npm, package: "undici", installed: "6.19.8", source: "l", fixed: "6.21.1", fixSource: .ghsa)
        let cna = Finding(scope: main, vulnID: "CVE-1", cveID: "CVE-1", ecosystem: .npm, package: "undici", installed: "6.19.8", source: "l", fixed: "6.21.0", fixSource: .cnaRange)
        let other = Finding(scope: main, vulnID: "CVE-2", cveID: "CVE-2", ecosystem: .npm, package: "undici", installed: "6.19.8", source: "l")
        let elsewhere = Finding(scope: worktree, vulnID: "CVE-1", cveID: "CVE-1", ecosystem: .npm, package: "undici", installed: "6.19.8", source: "l")
        let merged = Matcher.merge(osv: [osv], cna: [cna, other, elsewhere])
        XCTAssertEqual(merged.map(\.vulnID), ["GHSA-1", "CVE-2", "CVE-1"])
        XCTAssertEqual(merged.last?.scope, worktree)
    }

    // MARK: Closing

    func testClosingOnRescanIsPerCheckout() {
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        func finding(_ scope: InventoryScope, _ version: String, status: FindingStatus = .open) -> Finding {
            Finding(scope: scope, vulnID: "CVE-1", cveID: "CVE-1", ecosystem: .npm, package: "undici", installed: version, source: "l",
                    status: status, firstSeenAt: old, lastSeenAt: old)
        }
        let previous = [finding(main, "6.19.8"), finding(main, "6.19.8", status: .fixing), finding(main, "6.18.0", status: .ignored),
                        finding(main, "6.17.0", status: .fixed), finding(worktree, "6.19.8"),
                        Finding(scope: main, vulnID: "CVE-9", cveID: "CVE-9", ecosystem: .npm, package: "lodash", installed: "4.17.20", source: "l", firstSeenAt: old, lastSeenAt: old),
                        finding(main, "6.16.0", status: .mitigated),
                        Finding(scope: main, vulnID: "CVE-8", cveID: "CVE-8", ecosystem: .npm, package: "lodash", installed: "4.17.20", source: "l",
                                status: .mitigated, mitigation: "guarded", firstSeenAt: old, lastSeenAt: old)]
        let rescanned = [item(.npm, "undici", "6.21.1"), item(.npm, "lodash", "4.17.20")]
        let after = Matcher.closing(previous: previous, inventory: rescanned, scope: main, now: now)
        XCTAssertEqual(after[0].status, .fixed)
        XCTAssertEqual(after[0].closedAt, now)
        XCTAssertEqual(after[1].status, .fixed, "a fixing finding whose version left closes too")
        XCTAssertEqual(after[2].status, .ignored, "ignored stays ignored")
        XCTAssertNil(after[2].closedAt)
        XCTAssertEqual(after[3], previous[3], "already closed: untouched")
        XCTAssertEqual(after[4], previous[4], "the worktree's finding is not the main checkout's business")
        XCTAssertEqual(after[5].status, .open)
        XCTAssertEqual(after[5].lastSeenAt, now, "still present: last seen bumped")
        XCTAssertEqual(after[5].firstSeenAt, old)
        XCTAssertEqual(after[6].status, .fixed, "a mitigated finding closes when its version leaves, like an open one")
        XCTAssertEqual(after[7].status, .mitigated, "still installed: stays mitigated")
        XCTAssertEqual(after[7].lastSeenAt, now)
    }

    // MARK: Nix / Homebrew

    func testNixAliasTableAndMatching() {
        XCTAssertEqual(NixAliases.cpeProducts(for: "xz").first, CPEProduct("xz_utils", vendor: "tukaani"))
        XCTAssertTrue(NixAliases.cpeProducts(for: "python3").contains(CPEProduct("python", vendor: "python")))
        XCTAssertEqual(NixAliases.cpeProducts(for: "nodejs").first, CPEProduct("node.js", vendor: "nodejs"))
        XCTAssertEqual(NixAliases.cpeProducts(for: "openssl@3", ecosystem: .homebrew).first, CPEProduct("openssl", vendor: "openssl"))
        XCTAssertEqual(NixAliases.cpeProducts(for: "somethingelse"), [CPEProduct("somethingelse")])

        let mac = InventoryScope.thisMac
        let xz = InventoryItem(scope: mac, source: "nix profile", ecosystem: .nix, name: "xz", version: "5.6.0")
        let affected = [AffectedPackage(vendor: "Tukaani", product: "XZ Utils", ranges: [VersionRangeSpec(events: [.introduced("5.6.0"), .fixed("5.6.2")])], source: .cna)]
        let f = Matcher.fastPathFindings(cve: cve("CVE-2024-3094"), affected: affected, inventory: [xz, InventoryItem(scope: mac, source: "nix profile", ecosystem: .nix, name: "xz", version: "5.8.2")])
        XCTAssertEqual(f.count, 1)
        XCTAssertEqual(f.first?.installed, "5.6.0")
        XCTAssertEqual(f.first?.fixed, "5.6.2")
        XCTAssertEqual(f.first?.scope, .thisMac)

        // Vendor mismatch when the record states one: not a match.
        let wrongVendor = [AffectedPackage(vendor: "acme", product: "xz_utils", ranges: [VersionRangeSpec(events: [.introduced("0")])], source: .cna)]
        XCTAssertTrue(Matcher.fastPathFindings(cve: cve(), affected: wrongVendor, inventory: [xz]).isEmpty)
        // `n/a` vendor counts as unstated.
        let naVendor = [AffectedPackage(vendor: "n/a", product: "xz_utils", ranges: [VersionRangeSpec(events: [.introduced("0")])], source: .cna)]
        XCTAssertEqual(Matcher.fastPathFindings(cve: cve(), affected: naVendor, inventory: [xz]).count, 1)
        // No range: possible.
        let nameOnly = [AffectedPackage(vendor: "tukaani", product: "xz", source: .cna)]
        XCTAssertTrue(Matcher.fastPathFindings(cve: cve(), affected: nameOnly, inventory: [xz]).first!.possible)

        let node = InventoryItem(scope: mac, source: "homebrew", ecosystem: .homebrew, name: "node@22", version: "22.5.0")
        let nodeCVE = [AffectedPackage(vendor: "nodejs", product: "node.js", ranges: [VersionRangeSpec(events: [.introduced("22.0.0"), .fixed("22.5.1")])], source: .cna)]
        XCTAssertEqual(Matcher.fastPathFindings(cve: cve(), affected: nodeCVE, inventory: [node]).first?.fixed, "22.5.1")
    }

    // MARK: Watchlist

    func testWatchlistWholeWordCaseInsensitive() {
        let record = CVESummary(id: "CVE-1", title: "Caddy reverse proxy header smuggling", summary: "An issue in Coolify's deploy API.")
        let affected = [AffectedPackage(vendor: "Apple", product: "macOS", source: .cna)]
        let hits = Matcher.watchlistMatches(terms: ["caddy", "coolify", "macos", "Claude Code", "cad", "proxy header", ""], cve: record, affected: affected)
        XCTAssertEqual(hits, ["caddy", "coolify", "macos", "proxy header"])
    }
}
