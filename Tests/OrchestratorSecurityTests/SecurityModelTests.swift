import XCTest
@testable import OrchestratorSecurity

final class SecurityModelTests: XCTestCase {
    func testFindingIDIsStableAcrossRescans() {
        let scope = InventoryScope.checkout(projectID: UUID(), checkoutPath: "/repo")
        let a = Finding(scope: scope, vulnID: "GHSA-1", cveID: "CVE-2026-1", ecosystem: .npm, package: "undici",
                        installed: "6.19.8", source: "pnpm-lock.yaml")
        let b = Finding(scope: scope, vulnID: "GHSA-1", cveID: nil, ecosystem: .npm, package: "undici",
                        installed: "6.19.8", source: "pnpm-lock.yaml", fixed: "6.21.3", fixSource: .osv)
        XCTAssertEqual(a.id, b.id)
        XCTAssertTrue(a.noFix)
        XCTAssertFalse(b.noFix)
    }

    func testSeverityBands() {
        XCTAssertEqual(Severity(cvss: 9.8), .critical)
        XCTAssertEqual(Severity(cvss: 7.0), .high)
        XCTAssertEqual(Severity(cvss: 5.3), .medium)
        XCTAssertEqual(Severity(cvss: 0), .none)
    }

    func testDistroEcosystemFamily() {
        XCTAssertEqual(Ecosystem("Debian:12").family, "Debian")
        XCTAssertFalse(Ecosystem.nix.isOSVIndexed)
        XCTAssertTrue(Ecosystem("Alpine:v3.20").isOSVIndexed)
    }
}
