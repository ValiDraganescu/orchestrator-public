import Foundation
import OrchestratorCore

// The one thing that runs CVE Watch (spec §6–§8, §8b, §10, §11): the feed
// loops, inventory scans and OSV matching, enrichment (EPSS / NVD), field
// reports, alerts and the auto-fix queue. An actor, so nothing here ever
// runs on the main thread; the store observes it through
// `SecurityEngineEvent`s and reads the database itself.
//
// Restart-safe: every cursor and "next due" lives in `feed_state`; the
// auto-fix queue is re-derived from the findings table on every pump, so
// nothing in memory needs to survive a relaunch.
//
// The pipeline is split over extensions: feeds (`+Feeds`), inventory and
// OSV (`+Inventory`), field reports (`+FieldReports`), alerts + auto-fix
// (`+AutoFix`).

public actor SecurityEngine {
    public struct Configuration: Sendable {
        public var database: SecurityDatabase
        /// Network for the CVE List, KEV, EPSS and NVD.
        public var fetcher: HTTPFetching
        /// Network for OSV and Amazon's ALAS; defaults to `fetcher`.
        public var osvFetcher: HTTPFetching?
        /// The package registries (outdated check); defaults to `fetcher`.
        public var registry: PackageRegistryClient?
        public var inventory: InventoryProviding
        public var projects: SecurityProjectsProviding
        public var alerts: SecurityAlertSink
        /// nil disables Fix with agent (auto and manual).
        public var launcher: SecurityFixLauncher?
        /// What became of fix agents' pull requests; nil never asks (a PR
        /// then stays linked until main's scan closes the finding).
        public var pullRequests: PullRequestStateChecking?
        public var fieldReportEngine: FieldReportEngine
        public var settings: SecuritySettingsBox
        /// The NVD API key from the Keychain, read at each call.
        public var nvdAPIKey: @Sendable () -> String?
        public var now: @Sendable () -> Date

        public init(database: SecurityDatabase, fetcher: HTTPFetching = URLSessionFetcher(), osvFetcher: HTTPFetching? = nil,
                    inventory: InventoryProviding, projects: SecurityProjectsProviding, alerts: SecurityAlertSink,
                    launcher: SecurityFixLauncher? = nil, pullRequests: PullRequestStateChecking? = nil,
                    fieldReportEngine: FieldReportEngine = AskGrokFieldReportEngine(),
                    settings: SecuritySettingsBox = SecuritySettingsBox(), nvdAPIKey: @escaping @Sendable () -> String? = { nil },
                    now: @escaping @Sendable () -> Date = { Date() }) {
            self.database = database
            self.fetcher = fetcher
            self.osvFetcher = osvFetcher
            self.inventory = inventory
            self.projects = projects
            self.alerts = alerts
            self.launcher = launcher
            self.pullRequests = pullRequests
            self.fieldReportEngine = fieldReportEngine
            self.settings = settings
            self.nvdAPIKey = nvdAPIKey
            self.now = now
        }
    }

    let db: SecurityDatabase
    let fetcher: HTTPFetching
    let inventory: InventoryProviding
    let projectsProvider: SecurityProjectsProviding
    let alertSink: SecurityAlertSink
    let launcher: SecurityFixLauncher?
    let pullRequests: PullRequestStateChecking?
    let settingsBox: SecuritySettingsBox
    let nvdAPIKey: @Sendable () -> String?
    let now: @Sendable () -> Date
    let cveFeed: CVEFeed
    let kevFeed: KEVFeed
    let osv: OSVClient
    let amazon: AmazonLinuxAdvisories
    let epss: EPSSClient
    let reportRunner: FieldReportRunner
    let registry: PackageRegistryClient
    /// Scopes with a release check in progress.
    var releaseChecks: Set<InventoryScope> = []

    var eventHandler: (@Sendable (SecurityEngineEvent) -> Void)?
    var loops: [Task<Void, Never>] = []
    var runningSources: Set<FeedSource> = []
    /// Scopes with a scan in progress, and the ones asked again meanwhile.
    var scanning: Set<InventoryScope> = []
    var scanAgain: Set<InventoryScope> = []
    /// Findings whose launcher call is in flight (counted against the caps
    /// before `fixing` is written).
    var launching: Set<String> = []
    /// `(project, vuln)` keys that got their one automatic agent this run.
    var autoFixAttempted: Set<String> = []
    var fieldReportsInFlight: Set<String> = []
    /// ALAS advisories per Amazon Linux release, by package name, with when
    /// they were fetched (`amazonAdvisories(release:)` refreshes them).
    var amazonIndex: [String: (fetchedAt: Date, byPackage: [String: [OSVVulnerability]])] = [:]
    /// Every checkout's branch delta against its project's main branch, by
    /// checkout path (in memory: recomputed on change and on every sync).
    var deltas: [String: CheckoutDelta] = [:]
    /// Checkouts with a delta in progress, and the ones asked again meanwhile.
    var deltaRunning: Set<String> = []
    var deltaAgain: Set<String> = []
    /// Projects with a main sync in progress.
    var syncingMain: Set<UUID> = []

    public init(_ c: Configuration) {
        db = c.database
        fetcher = c.fetcher
        inventory = c.inventory
        projectsProvider = c.projects
        alertSink = c.alerts
        launcher = c.launcher
        pullRequests = c.pullRequests
        settingsBox = c.settings
        nvdAPIKey = c.nvdAPIKey
        now = c.now
        cveFeed = CVEFeed(database: c.database, fetcher: c.fetcher, now: c.now)
        kevFeed = KEVFeed(database: c.database, fetcher: c.fetcher, records: cveFeed, now: c.now)
        osv = OSVClient(fetcher: c.osvFetcher ?? c.fetcher)
        amazon = AmazonLinuxAdvisories(fetcher: c.osvFetcher ?? c.fetcher)
        epss = EPSSClient(fetcher: c.fetcher)
        reportRunner = FieldReportRunner(engine: c.fieldReportEngine)
        registry = c.registry ?? PackageRegistryClient(fetcher: c.fetcher, now: c.now)
    }

    var settings: SecuritySettings { settingsBox.value }

    // MARK: Events

    public func setEventHandler(_ handler: (@Sendable (SecurityEngineEvent) -> Void)?) {
        eventHandler = handler
    }

    func emit(_ event: SecurityEngineEvent) {
        eventHandler?(event)
    }

    public func feedStatus(_ source: FeedSource) -> FeedStatus {
        FeedStatus(db.feedState(source), running: runningSources.contains(source))
    }

    public func feedStatuses() -> [FeedSource: FeedStatus] {
        Dictionary(FeedSource.allCases.map { ($0, feedStatus($0)) }, uniquingKeysWith: { first, _ in first })
    }

    func setRunning(_ source: FeedSource, _ running: Bool) {
        if running { runningSources.insert(source) } else { runningSources.remove(source) }
        emit(.feedStatus(source, feedStatus(source)))
    }

    /// Records when the source should run again (the loops sleep until
    /// then; restart-safe).
    func scheduleNext(_ source: FeedSource, in delay: TimeInterval, error: String? = nil, ok: Bool = false) {
        var state = db.feedState(source) ?? FeedState(source: source)
        state.nextDueAt = now().addingTimeInterval(max(1, delay))
        if ok {
            state.lastOKAt = now()
            state.lastError = nil
        }
        if let error { state.lastError = error }
        try? db.putFeedState(state)
    }

    // MARK: Lifecycle

    /// Scans every project and this Mac, re-derives the auto-fix queue,
    /// then starts the loops. Idempotent: a second call restarts the loops.
    public func start() async {
        stopLoops()
        recheckStoredFindings()
        await projectsChanged()
        if settings.thisMac.enabled, db.feedState(.thisMac)?.nextDueAt.map({ $0 <= now() }) ?? true {
            await rescanThisMac()
        }
        _ = await pumpAutoFix()
        loops = [
            loop(.cveList) { [self] in await cveListPass() },
            loop(.kev) { [self] in await kevPass() },
            loop(.epss) { [self] in await epssPass() },
            loop(.osv) { [self] in await osvMaintenancePass() },
            loop(.thisMac) { [self] in await rescanThisMac() },
            loop(.releases) { [self] in await releasesPass() },
            mainSyncLoop(),
        ]
    }

    public func stop() {
        stopLoops()
        inventory.stopWatching()
    }

    private func stopLoops() {
        for task in loops { task.cancel() }
        loops = []
    }

    func isEnabled(_ source: FeedSource) -> Bool {
        let s = settings
        switch source {
        case .cveList: return s.cveList.enabled
        case .kev: return s.kev.enabled
        case .epss: return s.epss.enabled
        case .osv: return s.osv.enabled
        case .nvd: return s.nvdEnabled
        case .thisMac: return s.thisMac.enabled
        case .releases: return s.releases.enabled
        }
    }

    /// One source's loop: sleep until `feed_state.next_due_at`, run the
    /// pass (which schedules the next due), repeat. A disabled source is
    /// re-checked every minute; a long sleep is capped at an hour so a
    /// shorter interval in Settings takes effect.
    private func loop(_ source: FeedSource, pass: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                guard await self.isEnabled(source) else {
                    if !(await Self.sleep(60)) { return }
                    continue
                }
                let wait = await self.secondsUntilDue(source)
                if wait > 0 {
                    if !(await Self.sleep(min(wait, 3600))) { return }
                    continue
                }
                await pass()
            }
        }
    }

    func secondsUntilDue(_ source: FeedSource) -> TimeInterval {
        guard let due = db.feedState(source)?.nextDueAt else { return 0 }
        return due.timeIntervalSince(now())
    }

    /// False when cancelled.
    static func sleep(_ seconds: TimeInterval) async -> Bool {
        do {
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            return true
        } catch {
            return false
        }
    }

    /// Every feed once, now (the toolbar's Sync now).
    public func syncNow() async {
        if settings.cveList.enabled { await cveListPass() }
        if settings.kev.enabled { await kevPass() }
        if settings.epss.enabled { await epssPass() }
        if settings.osv.enabled { await osvMaintenancePass(force: true) }
        if settings.releases.enabled { await releasesPass(force: true) }
    }

    // MARK: Projects

    /// Re-reads the projects. Each project has ONE report, its main
    /// branch's, stored under its main checkout's scope; every checkout
    /// (worktrees and the main checkout itself) gets a branch delta.
    /// A project that disappeared is retired (its open findings close);
    /// another scope of a live project (a worktree's, from before reports
    /// were main-only) is purged. A new project, or one whose default
    /// branch moved, is synced; new checkouts get their delta; the watcher
    /// is pointed at every checkout. Only `autoScan` projects (starred) are
    /// synced or watched; the rest wait for a Rescan by hand.
    public func projectsChanged() async {
        let projects = await projectsProvider.projects()
        let liveIDs = Set(projects.map(\.id))
        let wanted = Set(projects.compactMap { p in p.mainCheckout.map { InventoryScope.checkout(projectID: p.id, checkoutPath: $0) } })
        let known = Set(db.inventoryScopes().filter { $0 != .thisMac })
        for gone in known.subtracting(wanted) {
            if let pid = gone.projectID, liveIDs.contains(pid) { purge(scope: gone) } else { retire(scope: gone) }
        }
        let checkouts = Set(projects.flatMap(\.checkouts))
        for path in deltas.keys where !checkouts.contains(path) {
            deltas.removeValue(forKey: path)
            emit(.checkoutDelta(path: path, nil))
        }
        inventory.watch(checkouts: projects.filter(\.autoScan).flatMap(\.checkouts)) { [weak self] path in
            guard let self else { return }
            Task { await self.checkoutChanged(path) }
        }
        for p in projects where p.autoScan {
            guard let main = p.mainCheckout else { continue }
            let head = db.mainHead(projectID: p.id)
            let branchMoved = head.map { h in p.defaultBranch.map { $0 != h.branch } ?? false } ?? true
            if branchMoved || !known.contains(.checkout(projectID: p.id, checkoutPath: main)) {
                await syncMain(project: p, fetch: true, force: branchMoved)
            } else {
                for path in p.checkouts where deltas[path] == nil { await refreshDelta(project: p, checkout: path, alert: false) }
            }
        }
    }

    /// A scope that is no longer a report (a worktree's): its rows and
    /// findings go without closing anything (nothing was fixed).
    func purge(scope: InventoryScope) {
        try? db.deleteInventory(scope: scope)
        try? db.deleteFindings(scope: scope)
        try? db.replaceScanReport(scope: scope, sources: [], problems: [], scannedAt: now())
        emit(.inventoryChanged(scope, problems: []))
        emit(.findingsChanged)
    }

    /// A checkout that no longer exists: its rows go, its open findings
    /// close (nothing is installed there any more).
    func retire(scope: InventoryScope) {
        try? db.deleteInventory(scope: scope)
        for f in db.findings(scope: scope) where f.status == .open || f.status == .fixing {
            try? db.closeFinding(id: f.id, at: now())
        }
        emit(.inventoryChanged(scope, problems: []))
        emit(.findingsChanged)
    }

    /// The watcher saw a lockfile change in `path`: its branch delta is
    /// recomputed (and alerts on what it newly brings in). The report is
    /// main's, read from git, so a change on disk never rescans it, except
    /// in a project without git, whose main checkout's disk is the report.
    func checkoutChanged(_ path: String) async {
        let projects = await projectsProvider.projects()
        guard let p = projects.first(where: { $0.checkouts.contains(path) }), p.autoScan else { return }
        if path == p.mainCheckout, db.mainHead(projectID: p.id)?.sha == nil {
            await rescan(scope: .checkout(projectID: p.id, checkoutPath: path))
            return
        }
        await refreshDelta(project: p, checkout: path, alert: true)
    }

    // MARK: Findings the user acts on

    public func ignore(findingID: String, reason: String, reviewInDays: Int?) async {
        let reviewAt = reviewInDays.map { now().addingTimeInterval(Double($0) * 24 * 3600) }
        try? db.ignoreFinding(id: findingID, reason: reason, reviewAt: reviewAt)
        emit(.findingsChanged)
    }

    public func unignore(findingID: String) async {
        guard let f = db.finding(id: findingID), f.status == .ignored else { return }
        try? db.setFindingStatus(id: findingID, status: .open)
        if let fresh = db.finding(id: findingID) { await afterFindingsChanged([fresh]) }
    }

    /// The agent's terminal went away without a rescan closing the
    /// finding (or its pull request was closed unmerged): back to `open`,
    /// no automatic retry this run.
    public func clearAgent(findingID: String) async {
        guard let f = db.finding(id: findingID), f.status == .fixing else { return }
        try? db.setFindingAgent(id: findingID, sessionID: nil)
        autoFixAttempted.insert(Self.autoFixKey(f))
        emit(.findingsChanged)
        _ = await pumpAutoFix()
    }

    // MARK: After findings changed

    /// The tail of every pipeline step that produced or re-saw findings:
    /// EPSS / NVD for their CVEs, automatic field reports, the auto-fix
    /// pump, then the alerts (which say when an agent was started).
    func afterFindingsChanged(_ findings: [Finding]) async {
        defer { emit(.findingsChanged) }
        guard !findings.isEmpty else {
            _ = await pumpAutoFix()
            return
        }
        var seen = Set<String>()
        let cveIDs = findings.compactMap(\.cveID).filter { seen.insert($0).inserted }
        await enrich(cveIDs: cveIDs)
        // Grok's budget goes to what can alert: This Mac and starred projects.
        let auto = Set((await projectsProvider.projects()).filter(\.autoScan).map(\.id))
        var reportSeen = Set<String>()
        autoFieldReports(cveIDs: findings.filter { $0.scope.projectID.map(auto.contains) ?? true }
            .compactMap(\.cveID).filter { reportSeen.insert($0).inserted })
        let started = await pumpAutoFix()
        let fresh = findings.compactMap { db.finding(id: $0.id) }
        await deliverAlerts(for: fresh, started: started)
    }
}
