import Foundation
import XCTest
@testable import OrchestratorSecurity

/// RPM images (Red Hat UBI, AlmaLinux, Rocky, Amazon Linux): the rpm
/// database read out of the image, rpm's version order, OSV's Red Hat
/// repositories, Amazon's ALAS feed. Fixtures: rows of the real rpmdb of
/// `minio/minio:latest` (UBI 9) and `opensearchproject/opensearch:2.19.6`
/// (Amazon Linux 2023), the whole Berkeley DB `Packages` of
/// `ubi8/ubi-micro` (gzipped), real OSV advisories, and four real updates
/// of Amazon Linux 2023's `updateinfo.xml`.
final class RPMDistroTests: XCTestCase {
    // MARK: rpm version order

    func testRPMVersionOrder() {
        let less: [(String, String)] = [
            ("1:3.0.7-24.el9", "1:3.0.7-28.el9_4"),
            ("3.0.7-28.el9_4", "1:3.0.7-24.el9"),          // a missing epoch is 0
            ("1.0", "1.0a"),
            ("1.0a", "1.0.1"),                               // digits beat letters
            ("1.0~rc1", "1.0"),                              // ~ sorts before the end
            ("1.0", "1.0^git1"),                             // ^ after the end
            ("2.9", "2.10"),
            ("8.21.0-5.amzn2023.0.1", "8.21.0-5.amzn2023.0.2"),
            ("5.42.0-001", "5.42.0-2"),                      // leading zeros ignored
        ]
        for (a, b) in less {
            XCTAssertEqual(VersionCompare.compare(a, b, scheme: .rpm), .orderedAscending, "\(a) < \(b)")
            XCTAssertEqual(VersionCompare.compare(b, a, scheme: .rpm), .orderedDescending, "\(b) > \(a)")
        }
        XCTAssertEqual(VersionCompare.compare("1.0", "1.0-3.el9", scheme: .rpm), .orderedSame, "a bare version matches any release")
        XCTAssertEqual(VersionCompare.compare("0:1.2-1", "1.2-1", scheme: .rpm), .orderedSame)
        XCTAssertEqual(Ecosystem("Red Hat:enterprise_linux:9").versionScheme, .rpm)
        XCTAssertEqual(Ecosystem("Amazon Linux:2023").versionScheme, .rpm)
    }

    // MARK: rpm databases

    func testSqliteRPMDatabaseOfUBI9() throws {
        let packages = try RPMDatabase.sqlite(main: InventoryFixtures.data("docker/rpmdb-ubi9-minio.sqlite"), wal: nil).packages()
        XCTAssertEqual(packages.map(\.name), ["redhat-release", "glibc", "bash", "libcap"], "gpg-pubkey rows are signing keys, not packages")
        let glibc = try XCTUnwrap(packages.first { $0.name == "glibc" })
        XCTAssertNil(glibc.epoch)
        XCTAssertEqual(glibc.evr, "2.34-168.el9_6.23", "no epoch, no prefix")
        XCTAssertTrue(glibc.sourceRPM?.hasPrefix("glibc-2.34") == true)
        XCTAssertNotNil(glibc.arch)
    }

    func testSqliteRPMDatabaseOfAmazonLinux2023() throws {
        let packages = try RPMDatabase.sqlite(main: InventoryFixtures.data("docker/rpmdb-al2023-opensearch.sqlite"), wal: Data()).packages()
        let libs = try XCTUnwrap(packages.first { $0.name == "openssl-libs" })
        XCTAssertEqual(libs.epoch, 1)
        XCTAssertEqual(libs.evr, "1:3.5.8-1.amzn2023.0.1")
        XCTAssertEqual(packages.first { $0.name == "curl-minimal" }?.evr, "8.21.0-5.amzn2023.0.1")
    }

    func testBerkeleyRPMDatabaseOfUBI8() throws {
        let gz = InventoryFixtures.data("docker/rpm-Packages-ubi8-micro.gz")
        let data = try XCTUnwrap(Gzip.decompress(gz))
        XCTAssertEqual(data.count, 2_289_664)
        let packages = try RPMDatabase.berkeley(data).packages()
        XCTAssertGreaterThan(packages.count, 15)
        let glibc = try XCTUnwrap(packages.first { $0.name == "glibc" })
        XCTAssertTrue(glibc.release.contains("el8"), glibc.release)
        XCTAssertEqual(Set(packages.map(\.name)).count, packages.count, "each package once")
        XCTAssertThrowsError(try RPMDatabase.berkeley(Data(repeating: 0, count: 4096)).packages())
    }

    func testImageItemsFromAnRPMDatabase() throws {
        let packages = try RPMDatabase.sqlite(main: InventoryFixtures.data("docker/rpmdb-ubi9-minio.sqlite"), wal: nil).packages()
        let result = ImageOSInventory.items(osRelease: InventoryFixtures.text("docker/os-release-ubi9.txt"), dpkgStatus: nil, apkInstalled: nil,
                                            rpmPackages: packages + packages, context: InventoryFixtures.context("compose.yml"),
                                            pathPrefix: ["compose.yml", "services.minio.image"])
        XCTAssertNil(result.problem)
        XCTAssertEqual(result.items.count, Set(packages.map { "\($0.name)@\($0.evr)" }).count, "multilib duplicates fold")
        let glibc = try XCTUnwrap(result.items.first { $0.name == "glibc" })
        XCTAssertEqual(glibc.ecosystem, Ecosystem("Red Hat:enterprise_linux:9"))
        XCTAssertEqual(glibc.version, "2.34-168.el9_6.23")
        XCTAssertEqual(glibc.depPath, "compose.yml › services.minio.image")
    }

    // MARK: matching

    func testRedHatRowsAreAskedUnderBothRepositories() {
        let item = InventoryItem(scope: .thisMac, source: "minio", ecosystem: Ecosystem("Red Hat:enterprise_linux:9"),
                                 name: "openssl-libs", version: "1:3.0.7-24.el9", direct: false, depPath: nil)
        XCTAssertEqual(OSVQuery.queries(for: item).map(\.ecosystem.rawValue),
                       ["Red Hat:enterprise_linux:9::baseos", "Red Hat:enterprise_linux:9::appstream"])
        var amazon = item
        amazon.ecosystem = Ecosystem("Amazon Linux:2023")
        XCTAssertTrue(OSVQuery.queries(for: amazon).isEmpty, "OSV has no Amazon Linux")
    }

    func testRedHatAdvisoryMatchesTheBaseOSPackage() throws {
        let rhsa = try MatchingFixtures.vuln("osv-RHSA-2024-6783")
        let item = InventoryItem(scope: .thisMac, source: "minio", ecosystem: Ecosystem("Red Hat:enterprise_linux:9"),
                                 name: "openssl-libs", version: "1:3.0.7-24.el9", direct: false, depPath: nil)
        let f = try XCTUnwrap(Matcher.osvFindings(for: item, vulns: [rhsa]).first)
        XCTAssertEqual(f.cveID, "CVE-2024-6119")
        XCTAssertEqual(f.fixed, "1:3.0.7-28.el9_4")
        XCTAssertEqual(f.fixSource, .osv)
        var patched = item
        patched.version = "1:3.0.7-28.el9_4"
        XCTAssertTrue(Matcher.osvFindings(for: patched, vulns: [rhsa]).isEmpty)
        var rhel8 = item
        rhel8.ecosystem = Ecosystem("Red Hat:enterprise_linux:8")
        XCTAssertTrue(Matcher.osvFindings(for: rhel8, vulns: [rhsa]).isEmpty, "RHEL 9 advisory, RHEL 8 row")
    }

    /// DEBIAN-CVE-2024-6119 lists Debian 12 (fixed 3.0.14-1~deb12u2) and
    /// 13/14 (fixed 3.3.2-1): a patched bookworm must not take trixie's range.
    func testDistroReleasesAreExact() throws {
        let vuln = try MatchingFixtures.vuln("osv-DEBIAN-CVE-2024-6119")
        let item = InventoryItem(scope: .thisMac, source: "postgres:16", ecosystem: Ecosystem("Debian:12"),
                                 name: "openssl", version: "3.0.14-1~deb12u2", direct: false, depPath: nil)
        XCTAssertTrue(Matcher.osvFindings(for: item, vulns: [vuln]).isEmpty)
        var old = item
        old.version = "3.0.11-1~deb12u2"
        XCTAssertEqual(Matcher.osvFindings(for: old, vulns: [vuln]).first?.fixed, "3.0.14-1~deb12u2")
    }

    // MARK: Amazon Linux (ALAS)

    func testUpdateInfoParsesOneAdvisoryPerCVE() throws {
        let vulns = AmazonLinuxAdvisories.parseUpdateInfo(try MatchingFixtures.data("alas2023-updateinfo.xml"), release: "2023")
        let openssl = vulns.filter { $0.id.hasPrefix("ALAS2023-2026-3204/") }
        XCTAssertEqual(openssl.count, 11)
        XCTAssertEqual(Array(openssl.map(\.cveID).prefix(3)), ["CVE-2026-35189", "CVE-2026-35191", "CVE-2026-42772"])
        let first = try XCTUnwrap(openssl.first)
        XCTAssertEqual(first.aliases, ["CVE-2026-35189", "ALAS2023-2026-3204"])
        let libs = try XCTUnwrap(first.affected.first { $0.package == "openssl-libs" })
        XCTAssertEqual(libs.fixedVersions, ["1:3.5.8-1.amzn2023.0.3"])
        XCTAssertEqual(libs.ecosystem, Ecosystem("Amazon Linux:2023"))
        XCTAssertEqual(libs.source, .vendor)
        XCTAssertEqual(first.affected.filter { $0.package == "openssl-libs" }.count, 1, "one entry across arches")
        XCTAssertEqual(first.references, ["https://alas.aws.amazon.com/AL2023/ALAS2023-2026-3204.html"])
        XCTAssertNotNil(first.severity)
        let noCVE = try XCTUnwrap(vulns.first { $0.id == "ALAS2023-2023-012" })
        XCTAssertNil(noCVE.cveID)
    }

    func testUpdateInfoComesThroughMirrorListAndRepomd() async throws {
        let fetcher = OSVFakeFetcher()
        fetcher.enqueue("/al2023/core/mirrors/latest/x86_64/mirror.list", data: Data("https://cdn.example.test/al2023/core/guids/abc/x86_64/\n".utf8))
        fetcher.enqueue("/al2023/core/guids/abc/x86_64/repodata/repomd.xml", data: try MatchingFixtures.data("alas2023-repomd.xml"))
        fetcher.enqueue("/al2023/core/guids/abc/x86_64/repodata/updateinfo.xml.gz", data: try MatchingFixtures.data("alas2023-updateinfo.xml.gz"))
        let vulns = try await AmazonLinuxAdvisories(fetcher: fetcher).advisories(release: "2023")
        XCTAssertEqual(vulns.count, 2 + 1 + 11 + 1)
        XCTAssertEqual(fetcher.calls.last?.request.url?.host, "cdn.example.test")
    }

    func testAmazonLinuxRowGetsAVendorFinding() async throws {
        let h = EngineHarness(db: try makeDatabase())
        h.settings.value.osv.enabled = true
        h.osvFetcher.enqueue("/al2023/core/mirrors/latest/x86_64/mirror.list", data: Data("https://cdn.example.test/repo/\n".utf8))
        h.osvFetcher.enqueue("/repo/repodata/repomd.xml", data: try MatchingFixtures.data("alas2023-repomd.xml"))
        h.osvFetcher.enqueue("/repo/repodata/updateinfo.xml.gz", data: try MatchingFixtures.data("alas2023-updateinfo.xml.gz"))
        // The real rows of opensearch's rpmdb: openssl-libs 1:3.5.8-1.amzn2023.0.1
        // (ALAS2023-2026-3204 fixes it in …0.3), curl-minimal 8.21.0-5.amzn2023.0.1.
        let packages = try RPMDatabase.sqlite(main: InventoryFixtures.data("docker/rpmdb-al2023-opensearch.sqlite"), wal: nil).packages()
        let rows = ImageOSInventory.items(osRelease: InventoryFixtures.text("docker/os-release-amzn2023.txt"), dpkgStatus: nil, apkInstalled: nil,
                                          rpmPackages: packages, context: ParseContext(scope: .thisMac, source: "docker image opensearch"),
                                          pathPrefix: ["opensearchproject/opensearch:2.19.6"]).items
        h.inventory.set(.thisMac, rows)
        await h.engine.rescan(scope: .thisMac)
        let findings = h.db.findings(scope: .thisMac)
        let openssl = findings.filter { $0.package == "openssl-libs" }
        XCTAssertEqual(openssl.count, 11, "one finding per CVE of the advisory")
        let f = try XCTUnwrap(openssl.first { $0.cveID == "CVE-2026-35189" })
        XCTAssertEqual(f.vulnID, "ALAS2023-2026-3204/CVE-2026-35189")
        XCTAssertEqual(f.installed, "1:3.5.8-1.amzn2023.0.1")
        XCTAssertEqual(f.fixed, "1:3.5.8-1.amzn2023.0.3")
        XCTAssertEqual(f.fixSource, .vendor)
        XCTAssertFalse(f.possible)
        XCTAssertNotNil(h.db.summary(id: "CVE-2026-35189"), "a stub record from the advisory")
        XCTAssertTrue(h.db.affected(cveIDs: ["CVE-2026-35189"]).contains { $0.package.source == .vendor })
        XCTAssertFalse(h.osvFetcher.calls.contains { $0.request.url?.path == "/v1/querybatch" }, "Amazon rows never go to OSV")

        // Cached: the patched image rescans without fetching, and the findings close.
        let calls = h.osvFetcher.calls.count
        h.inventory.set(.thisMac, rows.map { row in
            var row = row
            if row.name == "openssl-libs" { row.version = "1:3.5.8-1.amzn2023.0.3" }
            return row
        })
        await h.engine.rescan(scope: .thisMac)
        XCTAssertEqual(h.osvFetcher.calls.count, calls)
        XCTAssertTrue(h.db.findings(scope: .thisMac).filter { $0.package == "openssl-libs" }.allSatisfy { $0.status == .fixed })
    }

    // MARK: scanner skips

    func testTestFixturesAreNotInventory() {
        XCTAssertTrue(InventorySkips.skips(relativePath: "Tests/OrchestratorSecurityTests/Fixtures/inventory/docker/docker-compose.visit.yml"))
        XCTAssertTrue(InventorySkips.skips(relativePath: "pkg/parser/testdata/go.mod"))
        XCTAssertTrue(InventorySkips.skips(relativePath: "src/__fixtures__/package-lock.json"))
        XCTAssertFalse(InventorySkips.skips(relativePath: "local/opensearch/compose.yml"))
    }

    // MARK: live

    /// `CVE_LIVE=1`: every local image of an RPM distro, read through the
    /// real daemon, Amazon Linux rows matched against the real ALAS feed.
    func testLiveRPMImages() async throws {
        try XCTSkipUnless(InventoryFixtures.liveEnabled, "set CVE_LIVE=1 to run against the real daemon")
        let reader = DockerImageReader()
        guard await reader.daemonAnswers() else { throw XCTSkip("docker daemon not answering") }
        let wanted = ["minio/minio", "minio/mc", "opensearchproject/opensearch", "registry.access.redhat.com/ubi8/ubi-micro", "amazonlinux"]
        let images = try await reader.listImages().filter { wanted.contains($0.repository) }
        guard !images.isEmpty else { throw XCTSkip("no RPM images pulled") }
        let alas = AmazonLinuxAdvisories()
        var index: [String: [String: [OSVVulnerability]]] = [:]
        for image in images {
            let contents = try await reader.read(image.reference)
            let label = "\(image.repository):\(image.tag)"
            let result = ImageOSInventory.items(osRelease: contents.osRelease, dpkgStatus: contents.dpkgStatus, apkInstalled: contents.apkInstalled,
                                                rpmPackages: contents.rpmPackages, context: ParseContext(scope: .thisMac, source: label),
                                                pathPrefix: [label])
            XCTAssertNil(result.problem, label)
            XCTAssertFalse(result.items.isEmpty, label)
            var findings: [Finding] = []
            if let eco = result.items.first?.ecosystem, eco.isAmazonLinux {
                let release = String(eco.rawValue.dropFirst("Amazon Linux:".count))
                if index[release] == nil {
                    var byPackage: [String: [OSVVulnerability]] = [:]
                    for v in try await alas.advisories(release: release) {
                        for name in Set(v.affected.compactMap(\.package)) { byPackage[name, default: []].append(v) }
                    }
                    index[release] = byPackage
                }
                for item in result.items { findings += Matcher.osvFindings(for: item, vulns: index[release]?[item.name] ?? []) }
            }
            print("LIVE rpm \(label): \(result.items.first?.ecosystem.rawValue ?? "?") · \(result.items.count) packages · \(findings.count) ALAS findings"
                  + (findings.first.map { " e.g. \($0.package) \($0.installed) → \($0.fixed ?? "none") (\($0.vulnID))" } ?? ""))
        }
    }
}
