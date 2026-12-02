import XCTest
@testable import OrchestratorSecurity

final class SecurityAlertsTests: XCTestCase {
    let project = UUID()
    lazy var inProject = InventoryScope.checkout(projectID: project, checkoutPath: "/repo")

    func finding(_ scope: InventoryScope? = nil, possible: Bool = false, status: FindingStatus = .open) -> Finding {
        Finding(scope: scope ?? inProject, vulnID: "CVE-1", cveID: "CVE-1", ecosystem: .npm, package: "a", installed: "1.0.0", source: "lock",
                possible: possible, status: status)
    }

    func cve(_ severity: Severity?, kev: Bool = false) -> CVESummary {
        CVESummary(id: "CVE-1", severity: severity, kevAddedAt: kev ? Date() : nil)
    }

    func testDefaultRules() {
        let s = SecuritySettings()
        XCTAssertEqual(SecurityAlerts.level(finding: finding(), cve: cve(.high, kev: true), settings: s), .phone)
        XCTAssertEqual(SecurityAlerts.level(finding: finding(), cve: cve(.low, kev: true), settings: s), .phone, "KEV pages whatever the score")
        XCTAssertEqual(SecurityAlerts.level(finding: finding(), cve: cve(.high), settings: s), .notification)
        XCTAssertEqual(SecurityAlerts.level(finding: finding(), cve: cve(.critical), settings: s), .notification)
        XCTAssertEqual(SecurityAlerts.level(finding: finding(), cve: cve(.medium), settings: s), .badge)
        XCTAssertNil(SecurityAlerts.level(finding: finding(), cve: cve(.low), settings: s))
        XCTAssertEqual(SecurityAlerts.level(finding: finding(), cve: cve(nil), settings: s), .notification, "unscored counts as High")
        XCTAssertEqual(SecurityAlerts.level(finding: finding(), cve: nil, settings: s), .notification)
    }

    func testPossibleThisMacAndClosedNeverPage() {
        let s = SecuritySettings()
        XCTAssertEqual(SecurityAlerts.level(finding: finding(possible: true), cve: cve(.critical, kev: true), settings: s), .badge)
        XCTAssertNil(SecurityAlerts.level(finding: finding(possible: true), cve: cve(.low), settings: s))
        XCTAssertEqual(SecurityAlerts.level(finding: finding(.thisMac), cve: cve(.critical, kev: true), settings: s), .badge, "This Mac: a badge, no alarm")
        XCTAssertNil(SecurityAlerts.level(finding: finding(status: .ignored), cve: cve(.critical, kev: true), settings: s))
        XCTAssertNil(SecurityAlerts.level(finding: finding(status: .fixed), cve: cve(.critical, kev: true), settings: s))
        XCTAssertEqual(SecurityAlerts.level(finding: finding(status: .fixing), cve: cve(.critical, kev: true), settings: s), .phone)
    }

    func testSettingsChangeTheThresholds() {
        var s = SecuritySettings()
        s.unscoredTreatedAs = .medium
        XCTAssertEqual(SecurityAlerts.level(finding: finding(), cve: cve(nil), settings: s), .badge)
        s.phoneAlarmOnKEV = false
        XCTAssertEqual(SecurityAlerts.level(finding: finding(), cve: cve(.high, kev: true), settings: s), .notification)
        s.notificationMinimum = .critical
        XCTAssertEqual(SecurityAlerts.level(finding: finding(), cve: cve(.high), settings: s), .badge)
        s.badgeMinimum = .critical
        XCTAssertNil(SecurityAlerts.level(finding: finding(), cve: cve(.high), settings: s))
    }

    func testDedupAndEscalation() {
        XCTAssertNil(SecurityAlerts.decide(level: nil, alreadySent: []))
        XCTAssertNil(SecurityAlerts.decide(level: .badge, alreadySent: []), "badges are summaries, never delivered")
        XCTAssertEqual(SecurityAlerts.decide(level: .notification, alreadySent: []), .notification)
        XCTAssertNil(SecurityAlerts.decide(level: .notification, alreadySent: [.notification]))
        XCTAssertEqual(SecurityAlerts.decide(level: .phone, alreadySent: [.notification]), .phone, "KEV added later: again, louder")
        XCTAssertNil(SecurityAlerts.decide(level: .notification, alreadySent: [.phone]), "never quieter after louder")
    }
}

final class SecuritySettingsTests: XCTestCase {

    func testRoundTripThroughUserDefaults() throws {
        let suite = "SecuritySettingsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(SecuritySettings.load(from: defaults), SecuritySettings(), "nothing stored: the defaults")

        var s = SecuritySettings()
        s.cveList = .init(enabled: false, interval: 900)
        s.unscoredTreatedAs = .critical
        s.fieldReportDailyBudgetUSD = 12.5
        s.autoFixCritical = true
        s.maxAutoFixTotal = 9
        s.save(to: defaults)
        XCTAssertEqual(SecuritySettings.load(from: defaults), s)
        XCTAssertNotNil(defaults.data(forKey: SecuritySettings.defaultsKey))
    }

    func testOlderBlobsDecodeWithDefaultsForMissingKeys() throws {
        let partial = Data(#"{"autoFixKEV": false, "badgeMinimum": 1, "nonsense": true, "kev": {"enabled": true}}"#.utf8)
        let s = try JSONDecoder().decode(SecuritySettings.self, from: partial)
        XCTAssertFalse(s.autoFixKEV)
        XCTAssertEqual(s.badgeMinimum, .low)
        XCTAssertEqual(s.kev, SecuritySettings().kev, "a half-written source falls back whole")
        XCTAssertEqual(s.cveList.interval, 300)
        XCTAssertEqual(s.fieldReportDailyBudgetUSD, 5)
    }

}
