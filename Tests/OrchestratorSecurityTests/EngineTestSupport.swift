import Foundation
import XCTest
@testable import OrchestratorSecurity

// Fakes for the engine's seams and a builder for an engine over canned
// network (`FakeFetcher` for the CVE List / KEV / EPSS / NVD,
// `OSVFakeFetcher` for OSV), a fixed clock and a temp database.

/// Canned scans per scope; records watch calls. A project has no git
/// (its main checkout's disk is the report) until `setHead` gives it a
/// main branch; then its scans are "at a commit" and `setChanges` feeds
/// its checkouts' branch deltas.
final class FakeInventory: InventoryProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var scans: [InventoryScope: InventoryScan] = [:]
    private var heads: [UUID: MainBranchHead] = [:]
    private var changes: [String: CheckoutChanges] = [:]
    private(set) var scanCalls: [InventoryScope] = []
    /// `(scope, commit)` of every scan read from git.
    private(set) var commitScans: [(InventoryScope, String)] = []
    private(set) var fetches: [UUID] = []
    private(set) var watchedCheckouts: [String] = []
    private var onChange: (@Sendable (String) -> Void)?

    func set(_ scope: InventoryScope, _ items: [InventoryItem], problems: [ScanProblem] = []) {
        lock.lock(); defer { lock.unlock() }
        scans[scope] = InventoryScan(items: items, problems: problems)
    }

    /// Like the live provider, the checkout's mitigations file is read
    /// when the path exists (tests with a temp checkout).
    func scan(projectID: UUID, checkoutPath: String) async -> InventoryScan {
        lock.lock(); defer { lock.unlock() }
        let scope = InventoryScope.checkout(projectID: projectID, checkoutPath: checkoutPath)
        scanCalls.append(scope)
        var scan = scans[scope] ?? InventoryScan(items: [])
        if scan.mitigations.isEmpty, let entries = try? MitigationsFile.read(checkoutPath: checkoutPath) { scan.mitigations = entries }
        return scan
    }

    func setHead(_ head: MainBranchHead) {
        lock.lock(); defer { lock.unlock() }
        heads[head.projectID] = head
    }

    func setChanges(_ checkout: String, _ list: [DependencyChange], branch: String? = "feature", base: String = "base0") {
        lock.lock(); defer { lock.unlock() }
        changes[checkout] = CheckoutChanges(set: DependencyChangeSet(repo: checkout, base: base, head: "working tree", changes: list,
                                                                     baseFiles: [], headFiles: [], problems: []), branch: branch)
    }

    func mainHead(projectID: UUID, repo: String, pinned: String?, fetch: Bool) async -> MainBranchHead {
        lock.lock(); defer { lock.unlock() }
        if fetch { fetches.append(projectID) }
        return heads[projectID] ?? MainBranchHead(projectID: projectID, branch: pinned ?? "main")
    }

    func scan(projectID: UUID, checkoutPath: String, commit: String) async -> InventoryScan {
        lock.lock(); defer { lock.unlock() }
        let scope = InventoryScope.checkout(projectID: projectID, checkoutPath: checkoutPath)
        scanCalls.append(scope)
        commitScans.append((scope, commit))
        return scans[scope] ?? InventoryScan(items: [])
    }

    func checkoutChanges(checkout: String, mainCommit: String) async throws -> CheckoutChanges {
        lock.lock(); defer { lock.unlock() }
        guard let c = changes[checkout] else { throw LockfileParseError("no changes canned for \(checkout)") }
        return c
    }

    func scanThisMac() async -> InventoryScan {
        lock.lock(); defer { lock.unlock() }
        scanCalls.append(.thisMac)
        return scans[.thisMac] ?? InventoryScan(items: [])
    }

    func watch(checkouts: [String], onChange: @escaping @Sendable (String) -> Void) {
        lock.lock(); defer { lock.unlock() }
        watchedCheckouts = checkouts
        self.onChange = onChange
    }

    func stopWatching() {
        lock.lock(); defer { lock.unlock() }
        watchedCheckouts = []
        onChange = nil
    }

    /// Simulates the watcher firing.
    func fire(_ checkout: String) {
        lock.lock()
        let handler = onChange
        lock.unlock()
        handler?(checkout)
    }
}

final class FakeLauncher: SecurityFixLauncher, @unchecked Sendable {
    struct Launch {
        var finding: Finding
        var cve: CVESummary?
        var brief: String
        var mode: SecurityFixMode
        var session: UUID
        var base: MainBranchHead
    }
    private let lock = NSLock()
    private(set) var launches: [Launch] = []
    var failure: Error?

    func launch(finding: Finding, cve: CVESummary?, brief: String, mode: SecurityFixMode, base: MainBranchHead) async throws -> UUID {
        lock.lock(); defer { lock.unlock() }
        if let failure { throw failure }
        let session = UUID()
        launches.append(Launch(finding: finding, cve: cve, brief: brief, mode: mode, session: session, base: base))
        return session
    }

    func launches(project: UUID) -> [Launch] {
        lock.lock(); defer { lock.unlock() }
        return launches.filter { $0.finding.scope.projectID == project }
    }
}

final class FakeAlertSink: SecurityAlertSink, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var alerts: [SecurityAlert] = []
    private(set) var branchAlerts: [BranchAlert] = []

    func deliverBranch(_ alert: BranchAlert) async {
        lock.lock(); defer { lock.unlock() }
        branchAlerts.append(alert)
    }

    func deliver(_ alert: SecurityAlert) async {
        lock.lock(); defer { lock.unlock() }
        alerts.append(alert)
    }

    func alerts(level: SecurityAlertLevel) -> [SecurityAlert] {
        lock.lock(); defer { lock.unlock() }
        return alerts.filter { $0.level == level }
    }
}

/// Canned pull request states by URL.
final class FakePullRequests: PullRequestStateChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var states: [String: PullRequestState] = [:]

    func set(_ url: String, _ state: PullRequestState) {
        lock.lock(); defer { lock.unlock() }
        states[url] = state
    }

    func state(url: String) async -> PullRequestState? {
        lock.lock(); defer { lock.unlock() }
        return states[url]
    }
}

/// Everything one engine test needs, wired over fakes.
struct EngineHarness {
    static let now = CVEDate.parse("2026-10-22T12:00:00.000Z")!
    static let recordsPrefix = "https://raw.githubusercontent.com/CVEProject/cvelistV5/main/cves/"

    let db: SecurityDatabase
    let fetcher = FakeFetcher()
    let osvFetcher = OSVFakeFetcher()
    let inventory = FakeInventory()
    let launcher = FakeLauncher()
    let alerts = FakeAlertSink()
    let pullRequests = FakePullRequests()
    let projects = PushedProjects()
    let grok: FakeFieldReportEngine
    let settings: SecuritySettingsBox
    let engine: SecurityEngine

    init(db: SecurityDatabase, settings: SecuritySettings = EngineHarness.quietSettings(), grokCost: Double = 0.2, launcher enabled: Bool = true) {
        self.db = db
        let answer = FieldReportAnswer(text: "Nothing on X.\n```json\n{\"summary\": \"quiet\", \"fix\": {\"versions\": [\"6.21.1\"], \"confirmedBy\": \"maintainer\"}}\n```",
                                       sessionID: "s", costUSD: grokCost, durationMS: 100)
        grok = FakeFieldReportEngine(answer: answer)
        self.settings = SecuritySettingsBox(settings)
        engine = SecurityEngine(SecurityEngine.Configuration(
            database: db, fetcher: fetcher, osvFetcher: osvFetcher, inventory: inventory, projects: projects, alerts: alerts,
            launcher: enabled ? launcher : nil, pullRequests: pullRequests, fieldReportEngine: grok, settings: self.settings, nvdAPIKey: { nil }, now: { EngineHarness.now }))
    }

    /// Defaults with every network enrichment off, so a test switches on
    /// just what it exercises.
    static func quietSettings() -> SecuritySettings {
        var s = SecuritySettings()
        s.epss.enabled = false
        s.nvdEnabled = false
        s.osv.enabled = false
        s.fieldReportsAuto = false
        s.fieldReportsRefresh = false
        s.autoFixKEV = false
        s.autoFixCritical = false
        return s
    }

    // MARK: Canned feeds

    /// A CVE JSON 5 document for an npm package with one `lessThan` range
    /// (or an explicit version list when `fixedBelow` is nil).
    static func npmRecord(id: String, package: String, introduced: String = "0", fixedBelow: String?, affectedVersions: [String] = [],
                          cvss: Double? = nil, updated: String = "2026-10-21T21:15:17.882Z") -> Data {
        var versions: [[String: Any]] = []
        if let fixedBelow {
            versions.append(["version": introduced, "lessThan": fixedBelow, "status": "affected", "versionType": "semver"])
        }
        for v in affectedVersions { versions.append(["version": v, "status": "affected"]) }
        var cna: [String: Any] = [
            "title": "\(package) bug",
            "descriptions": [["lang": "en", "value": "\(package) has a bug"]],
            "affected": [["vendor": "nodejs", "product": package, "packageName": package, "collectionURL": "https://registry.npmjs.org", "versions": versions]],
            "references": [["url": "https://example.com/\(id)"]],
            "providerMetadata": ["shortName": "GitHub_M", "dateUpdated": updated],
        ]
        if let cvss {
            cna["metrics"] = [["cvssV3_1": ["baseScore": cvss, "vectorString": "CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:H/I:H/A:H", "version": "3.1"]]]
        }
        let doc: [String: Any] = [
            "dataType": "CVE_RECORD", "dataVersion": "5.1",
            "cveMetadata": ["cveId": id, "state": "PUBLISHED", "assignerShortName": "GitHub_M", "datePublished": "2026-10-21T21:00:00.000Z", "dateUpdated": updated],
            "containers": ["cna": cna],
        ]
        return try! JSONSerialization.data(withJSONObject: doc)
    }

    /// A CNA record naming only a vendor + product (no package name), the
    /// shape Nix / Homebrew rows match through `NixAliases`.
    static func productRecord(id: String, vendor: String, product: String, affectedVersions: [String], cvss: Double? = nil) -> Data {
        var cna: [String: Any] = [
            "title": "\(product) bug",
            "descriptions": [["lang": "en", "value": "\(product) has a bug"]],
            "affected": [["vendor": vendor, "product": product,
                          "versions": affectedVersions.map { ["version": $0, "status": "affected"] }]],
            "references": [["url": "https://example.com/\(id)"]],
            "providerMetadata": ["shortName": "mitre", "dateUpdated": "2026-10-21T21:15:17.882Z"],
        ]
        if let cvss {
            cna["metrics"] = [["cvssV3_1": ["baseScore": cvss, "vectorString": "CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:H/I:H/A:H", "version": "3.1"]]]
        }
        let doc: [String: Any] = [
            "dataType": "CVE_RECORD", "dataVersion": "5.1",
            "cveMetadata": ["cveId": id, "state": "PUBLISHED", "assignerShortName": "mitre",
                            "datePublished": "2026-10-21T21:00:00.000Z", "dateUpdated": "2026-10-21T21:15:17.882Z"],
            "containers": ["cna": cna],
        ]
        return try! JSONSerialization.data(withJSONObject: doc)
    }

    /// Serves a deltaLog with one batch naming `records`, and each record.
    func serveCVEList(_ records: [String: Data], fetchTime: String = "2026-10-21T21:26:28.869Z", etag: String = "\"log-1\"") {
        let entries: [[String: Any]] = records.keys.sorted().map { id in
            ["cveId": id, "githubLink": "\(Self.recordsPrefix)2026/x/\(id).json", "dateUpdated": fetchTime]
        }
        let log: [[String: Any]] = [["fetchTime": fetchTime, "numberOfChanges": entries.count, "new": entries, "updated": [], "error": []]]
        fetcher.set(CVEFeed.deltaLogURL, body: try! JSONSerialization.data(withJSONObject: log), headers: ["ETag": etag])
        for (id, data) in records { fetcher.set("\(Self.recordsPrefix)2026/x/\(id).json", body: data) }
    }

    func serveKEV(_ ids: [String], version: String = "2026.10.22", etag: String = "\"kev-1\"") {
        let entries: [[String: Any]] = ids.map { id in
            ["cveID": id, "vendorProject": "nodejs", "product": "undici", "vulnerabilityName": "\(id) exploited", "dateAdded": "2026-10-22",
             "shortDescription": "exploited", "requiredAction": "update", "dueDate": "2026-11-12", "knownRansomwareCampaignUse": "Unknown"]
        }
        let catalog: [String: Any] = ["catalogVersion": version, "dateReleased": "2026-10-22T00:00:00.000Z", "vulnerabilities": entries]
        fetcher.set(KEVFeed.catalogURL, body: try! JSONSerialization.data(withJSONObject: catalog), headers: ["ETag": etag])
    }

    /// Stores a record straight into the database (no feed pass).
    @discardableResult
    func store(_ data: Data, kev: Bool = false) throws -> CVERecord {
        let record = try CVERecord.decode(data)
        try db.upsert(record, now: Self.now)
        if kev { try db.markKEV(cveID: record.summary.id, addedAt: Self.now, dueAt: nil, ransomware: false) }
        return record
    }

    // MARK: Inventory helpers

    static func npm(_ scope: InventoryScope, _ name: String, _ version: String, source: String = "pnpm-lock.yaml", direct: Bool = true) -> InventoryItem {
        InventoryItem(scope: scope, source: source, ecosystem: .npm, name: name, version: version, direct: direct)
    }

    func project(_ name: String = "app", checkouts: [String], defaultBranch: String? = nil, autoScan: Bool = true) async -> SecurityProject {
        let p = SecurityProject(id: UUID(), name: name, checkouts: checkouts, defaultBranch: defaultBranch, autoScan: autoScan)
        var list = await projects.projects()
        list.append(p)
        await projects.set(list)
        return p
    }
}

extension XCTestCase {
    /// Polls `condition` until true or the timeout passes.
    func waitUntil(timeout: TimeInterval = 5, _ condition: @escaping () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return await condition()
    }
}
