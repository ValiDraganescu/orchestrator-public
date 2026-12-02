import XCTest
@testable import OrchestratorSecurity

/// The whole pipeline against the real world: the real CVE List, KEV and
/// OSV, real lockfiles of real projects on this Mac, the real Nix profile.
/// Opt-in (`CVE_LIVE=1`): it downloads the delta log and a week of records.
final class CVEWatchLiveTests: XCTestCase {
    func testEndToEndOnThisMac() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CVE_LIVE"] == "1", "set CVE_LIVE=1")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cve-live-\(UUID().uuidString)")
        let database = try SecurityDatabase(at: dir.appendingPathComponent("security.sqlite"))
        var settings = SecuritySettings()
        settings.fieldReportsAuto = false
        settings.autoFixKEV = false
        settings.nvdEnabled = false  // paced at 6.5 s a request without a key; covered by unit tests
        let repos = (ProcessInfo.processInfo.environment["CVE_LIVE_REPOS"] ?? "")
            .split(separator: ":").map(String.init)
        let projects = repos.map { SecurityProject(id: UUID(), name: ($0 as NSString).lastPathComponent, checkouts: [$0]) }
        let sink = FakeAlertSink()
        let engine = SecurityEngine(SecurityEngine.Configuration(
            database: database, inventory: LiveInventoryProvider(readImages: false),
            projects: PushedProjects(projects), alerts: sink,
            fieldReportEngine: FakeFieldReportEngine(answer: FieldReportAnswer(text: "")), settings: SecuritySettingsBox(settings)))

        let started = Date()
        let pass = await engine.cveListPass()
        print("live: CVE List pass \(Int(Date().timeIntervalSince(started)))s, \(pass.changedIDs.count) records, error \(pass.error ?? "none")")
        let kev = await engine.kevPass()
        print("live: KEV added \(kev.added.count), error \(kev.error ?? "none")")
        for project in projects {
            let t = Date()
            await engine.rescan(projectID: project.id, checkoutPath: project.checkouts[0])
            let items = database.inventory(scope: .checkout(projectID: project.id, checkoutPath: project.checkouts[0]))
            let findings = database.findings(projectID: project.id)
            print("live: \(project.name): \(items.count) packages, \(findings.count) findings in \(Int(Date().timeIntervalSince(t)))s")
            for f in findings.prefix(12) {
                let cve = f.cveID.flatMap { database.summary(id: $0) }
                print("live:   \(f.vulnID) \(f.cveID ?? "-") \(f.package) \(f.installed) → \(f.fixed ?? "NO FIX") [\(f.fixSource.rawValue)] \(cve?.severity?.label ?? "?") kev=\(cve?.isKEV ?? false) possible=\(f.possible) \(f.source)")
            }
        }
        await engine.rescanThisMac()
        let mac = database.findings(scope: .thisMac)
        print("live: This Mac: \(database.inventory(scope: .thisMac).count) packages, \(mac.count) findings")
        for f in mac.prefix(12) {
            print("live:   \(f.vulnID) \(f.package) \(f.installed) → \(f.fixed ?? "NO FIX") [\(f.fixSource.rawValue)] possible=\(f.possible)")
        }
        print("live: alerts \(sink.alerts.count) (\(Set(sink.alerts.map { "\($0.level)" }).sorted()))")
        XCTAssertNil(pass.error)
        XCTAssertGreaterThan(database.recordCount(), 100)
    }
}
