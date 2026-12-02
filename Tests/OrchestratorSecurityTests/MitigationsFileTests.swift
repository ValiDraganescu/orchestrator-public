import XCTest
@testable import OrchestratorSecurity

/// `.orchestrator/security-mitigations.json`: round trip, upsert by key,
/// matching a finding by advisory or CVE id.
final class MitigationsFileTests: XCTestCase {
    private var checkout = ""

    override func setUpWithError() throws {
        checkout = FileManager.default.temporaryDirectory.appendingPathComponent("mitigations-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: checkout, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: checkout)
    }

    func testReadIsEmptyWithoutAFileAndUpsertReplacesTheSameKey() throws {
        XCTAssertEqual(try MitigationsFile.read(checkoutPath: checkout), [])
        let at = Date(timeIntervalSince1970: 1_760_000_000)
        let path = try MitigationsFile.upsert(Mitigation(vulnID: "CVE-2025-22150", ecosystem: "npm", package: "undici", version: "6.19.8", note: "first", mitigatedAt: at), checkoutPath: checkout)
        XCTAssertEqual(path, checkout + "/.orchestrator/security-mitigations.json")
        try MitigationsFile.upsert(Mitigation(vulnID: "cve-2025-22150", ecosystem: "npm", package: "Undici", version: "6.19.8", note: "second", mitigatedAt: at), checkoutPath: checkout)
        try MitigationsFile.upsert(Mitigation(vulnID: "CVE-2025-22150", ecosystem: "npm", package: "undici", version: "6.19.9", note: "other version", mitigatedAt: at), checkoutPath: checkout)
        let entries = try MitigationsFile.read(checkoutPath: checkout)
        XCTAssertEqual(entries.map(\.note).sorted(), ["other version", "second"], "same vuln × package × version replaces; a new version is a new entry")
        XCTAssertEqual(entries.map(\.version), ["6.19.8", "6.19.9"], "sorted by vuln, package, version")
        XCTAssertEqual(entries.first?.mitigatedAt, at)

        let text = try String(contentsOf: MitigationsFile.url(checkoutPath: checkout), encoding: .utf8)
        XCTAssertTrue(text.contains("\"vuln_id\" : \"cve-2025-22150\""), "snake_case keys, pretty printed, for hand edits and diffs:\n\(text)")
        XCTAssertTrue(text.contains("\"mitigated_at\" : \"2025-10-09T"))
        XCTAssertTrue(text.hasSuffix("\n"))
    }

    func testMalformedFileThrowsInsteadOfReopeningEverything() throws {
        try FileManager.default.createDirectory(atPath: checkout + "/.orchestrator", withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: MitigationsFile.url(checkoutPath: checkout))
        XCTAssertThrowsError(try MitigationsFile.read(checkoutPath: checkout))
    }

    func testMatchUsesAdvisoryOrCVEIdAndTheInstalledVersion() {
        let scope = InventoryScope.checkout(projectID: UUID(), checkoutPath: "/repo")
        let f = Finding(scope: scope, vulnID: "GHSA-c76h-2ccp-4975", cveID: "CVE-2025-22150", ecosystem: .npm, package: "undici", installed: "6.19.8", source: "l")
        func m(_ id: String, _ version: String = "6.19.8", package: String = "undici", eco: String = "npm") -> Mitigation {
            Mitigation(vulnID: id, ecosystem: eco, package: package, version: version, note: "n")
        }
        XCTAssertNotNil(Mitigation.match([m("CVE-2025-22150")], finding: f))
        XCTAssertNotNil(Mitigation.match([m("ghsa-c76h-2ccp-4975")], finding: f), "the advisory id, any case")
        XCTAssertNil(Mitigation.match([m("CVE-2025-22150", "6.19.9")], finding: f), "another installed version")
        XCTAssertNil(Mitigation.match([m("CVE-2025-22150", package: "undici-types")], finding: f))
        XCTAssertNil(Mitigation.match([m("CVE-2025-22150", eco: "PyPI")], finding: f))
        XCTAssertNil(Mitigation.match([m("CVE-2025-99999")], finding: f))
    }
}
