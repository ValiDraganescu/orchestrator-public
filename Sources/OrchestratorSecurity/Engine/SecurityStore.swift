import Combine
import Foundation
import OrchestratorCore

// The one object the Security tab, Project ▸ Library ▸ Security, the
// badges and the `cve_*` handlers share (`@EnvironmentObject`, one per
// app). It owns the settings, wraps the engine, and publishes only what
// badges need (summaries, counts, feed chips): the row data comes through
// the async query methods (`SecurityStore+Queries`), which read the
// database off main and return values.
//
// Threading: every `@Published` change happens on the main actor; every
// database read runs in a detached task; the engine is an actor.

@MainActor
public final class SecurityStore: ObservableObject {
    /// One chip per source.
    @Published public private(set) var feedStatuses: [FeedSource: FeedStatus] = [:]
    /// Open findings per project (open + fixing), cheap to observe.
    @Published public private(set) var projectSummaries: [UUID: SecuritySummary] = [:]
    @Published public private(set) var thisMacSummary: SecuritySummary = .empty
    /// Open + fixing findings across every scope.
    @Published public private(set) var totalOpen: Int = 0
    @Published public private(set) var fieldReportsInFlight: Int = 0
    /// Bumped on every change the views may want to reload for.
    @Published public private(set) var changeCount: Int = 0
    /// Last scan's problems per scope (parse errors, skipped files), from
    /// `inventory_problems`.
    @Published public private(set) var scanProblems: [InventoryScope: [ScanProblem]] = [:]
    /// Watchlist terms matched by the latest feed passes (CVE id → terms).
    @Published public private(set) var recentWatchlistHits: [String: [String]] = [:]
    /// Scopes with a scan in progress and where it is.
    @Published public private(set) var scanning: [InventoryScope: ScanPhase] = [:]
    /// Each project's main branch (the ref its report is read from).
    @Published public private(set) var mainHeads: [UUID: MainBranchHead] = [:]
    /// Every checkout's branch delta against its project's main branch, by
    /// checkout path.
    @Published public private(set) var checkoutDeltas: [String: CheckoutDelta] = [:]
    /// Projects whose Rescan button is running (the fetch included).
    @Published public private(set) var rescanning: Set<UUID> = []
    @Published public var settings: SecuritySettings {
        didSet {
            guard settings != oldValue else { return }
            settingsBox.value = settings
            settings.save(to: defaults)
        }
    }

    public let database: SecurityDatabase
    public let engine: SecurityEngine
    let settingsBox: SecuritySettingsBox
    let projects: PushedProjects
    let defaults: UserDefaults
    private var started = false
    private var refreshScheduled = false

    /// `settings` and `projects` must be the ones the engine was built
    /// with (`SecurityStore.make` does that).
    public init(database: SecurityDatabase, engine: SecurityEngine, settings: SecuritySettingsBox, projects: PushedProjects,
                defaults: UserDefaults = .standard) {
        self.database = database
        self.engine = engine
        self.settingsBox = settings
        self.projects = projects
        self.defaults = defaults
        self.settings = settings.value
    }

    /// The app's constructor: settings from `UserDefaults`, a
    /// `PushedProjects` the app fills through `setProjects`, the engine
    /// over the given seams.
    public static func make(database: SecurityDatabase, inventory: InventoryProviding, alerts: SecurityAlertSink,
                            launcher: SecurityFixLauncher?, pullRequests: PullRequestStateChecking? = nil,
                            fieldReportEngine: FieldReportEngine = AskGrokFieldReportEngine(),
                            fetcher: HTTPFetching = URLSessionFetcher(), nvdAPIKey: @escaping @Sendable () -> String? = { nil },
                            defaults: UserDefaults = .standard) -> SecurityStore {
        let box = SecuritySettingsBox(SecuritySettings.load(from: defaults))
        let projects = PushedProjects()
        let engine = SecurityEngine(SecurityEngine.Configuration(
            database: database, fetcher: fetcher, inventory: inventory, projects: projects, alerts: alerts, launcher: launcher,
            pullRequests: pullRequests, fieldReportEngine: fieldReportEngine, settings: box, nvdAPIKey: nvdAPIKey))
        return SecurityStore(database: database, engine: engine, settings: box, projects: projects, defaults: defaults)
    }

    // MARK: Lifecycle

    /// Subscribes to the engine's events and loads the current state;
    /// nothing runs yet.
    public func attach() async {
        await engine.setEventHandler { [weak self] event in
            Task { @MainActor [weak self] in self?.handle(event) }
        }
        feedStatuses = await engine.feedStatuses()
        let db = database
        let projectIDs = await projects.projects().map(\.id)
        let heads = await Self.offMain { projectIDs.compactMap { db.mainHead(projectID: $0) } }
        for head in heads { mainHeads[head.projectID] = head }
        scheduleRefresh()
    }

    /// `attach` + the engine (scans, loops). Call once the project list has
    /// been pushed; `setProjects` later keeps it current.
    public func start() async {
        await attach()
        started = true
        await engine.start()
    }

    public func stop() async {
        started = false
        await engine.stop()
        await engine.setEventHandler(nil)
    }

    /// The app's project tree (ids, names, checkouts main first). Scopes
    /// that disappeared are retired; new checkouts are scanned.
    public func setProjects(_ list: [SecurityProject]) async {
        await projects.set(list)
        if started { await engine.projectsChanged() }
    }

    // MARK: Engine events

    func handle(_ event: SecurityEngineEvent) {
        switch event {
        case .feedStatus(let source, let status):
            feedStatuses[source] = status
        case .findingsChanged:
            scheduleRefresh()
        case .inventoryChanged(let scope, let problems):
            if problems.isEmpty { scanProblems.removeValue(forKey: scope) } else { scanProblems[scope] = problems }
            scheduleRefresh()
        case .fieldReportsInFlight(let n):
            fieldReportsInFlight = n
        case .watchlistHit(let cveID, let terms):
            recentWatchlistHits[cveID] = terms
            changeCount += 1
        case .scanning(let scope, let phase):
            if let phase { scanning[scope] = phase } else { scanning.removeValue(forKey: scope) }
            // The inventory rows are on disk before matching starts; let the
            // page show them under the "matching…" line.
            if case .matching = phase { changeCount += 1 }
        case .mainHeadChanged(let head):
            mainHeads[head.projectID] = head
        case .checkoutDelta(let path, let delta):
            if let delta { checkoutDeltas[path] = delta } else { checkoutDeltas.removeValue(forKey: path) }
        }
    }

    /// The project's checkouts' deltas, main checkout first then by path.
    public func deltas(projectID: UUID, mainCheckout: String?) -> [CheckoutDelta] {
        checkoutDeltas.values.filter { $0.projectID == projectID }.sorted { a, b in
            if (a.checkoutPath == mainCheckout) != (b.checkoutPath == mainCheckout) { return a.checkoutPath == mainCheckout }
            return a.checkoutPath < b.checkoutPath
        }
    }

    /// Any checkout of the project (or This Mac for nil) is scanning.
    public func isScanning(projectID: UUID?) -> Bool {
        if let projectID, rescanning.contains(projectID) { return true }
        return scanning.keys.contains { $0.projectID == projectID }
    }

    /// Coalesces bursts of events into one summary pass.
    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            await self.refreshSummaries()
        }
    }

    /// Recomputes the summaries off main and publishes them.
    public func refreshSummaries() async {
        let db = database
        let (byProject, mac, total, problems) = await Self.offMain {
            let findings = db.findings(status: .open) + db.findings(status: .fixing) + db.findings(status: .ignored) + db.findings(status: .mitigated)
            let ids = Array(Set(findings.compactMap(\.cveID)))
            let summaries = Dictionary(db.summaries(ids: ids).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let severityOf: (Finding) -> Severity? = { $0.cveID.flatMap { summaries[$0]?.severity } }
            let isKEV: (Finding) -> Bool = { $0.cveID.flatMap { summaries[$0]?.isKEV } ?? false }
            var byProject: [UUID: SecuritySummary] = [:]
            for (pid, group) in Dictionary(grouping: findings.filter { $0.scope.projectID != nil }, by: { $0.scope.projectID! }) {
                byProject[pid] = SecuritySummary.make(findings: group, severityOf: severityOf, isKEV: isKEV)
            }
            let mac = SecuritySummary.make(findings: findings.filter { $0.scope == .thisMac }, severityOf: severityOf, isKEV: isKEV)
            let total = findings.filter { $0.status == .open || $0.status == .fixing }.count
            return (byProject, mac, total, db.allScanProblems())
        }
        projectSummaries = byProject
        thisMacSummary = mac
        totalOpen = total
        scanProblems = problems
        changeCount += 1
    }

    /// The badge for one project (nil when it has nothing open).
    public func summary(projectID: UUID) -> SecuritySummary? {
        projectSummaries[projectID].flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: Actions

    public func syncNow() async {
        await engine.syncNow()
    }

    public func rescan(projectID: UUID, checkout: String) async {
        await engine.rescan(projectID: projectID, checkoutPath: checkout)
    }

    /// The Rescan button: fetch main, rescan its report, recompute every
    /// checkout's delta. Shown as running for at least `minimumRescanShown`
    /// so a scan that takes 20 ms still reads as work done; returns what it
    /// did for the toast.
    public func rescanProject(projectID: UUID) async -> RescanSummary? {
        guard rescanning.insert(projectID).inserted else { return nil }
        defer { rescanning.remove(projectID) }
        let started = Date()
        let summary = await engine.rescanProject(projectID: projectID)
        let left = Self.minimumRescanShown - Date().timeIntervalSince(started)
        if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
        return summary
    }

    public nonisolated static let minimumRescanShown: TimeInterval = 1.5

    public func rescanThisMac() async {
        await engine.rescanThisMac()
    }

    public func requestFieldReport(cveID: String, force: Bool = false) async -> FieldReportOutcome {
        await engine.requestFieldReport(cveID: cveID, force: force)
    }

    public func ignore(findingID: String, reason: String, reviewInDays: Int?) async {
        await engine.ignore(findingID: findingID, reason: reason, reviewInDays: reviewInDays)
    }

    public func unignore(findingID: String) async {
        await engine.unignore(findingID: findingID)
    }

    /// Records the mitigation in `checkout`'s file (the agent's worktree).
    /// The file's path, for the caller to commit.
    public func mitigate(findingID: String, note: String, checkout: String?) async throws -> String {
        try await engine.mitigate(findingID: findingID, note: note, checkout: checkout)
    }

    /// The text Copy for agent / Send to agent hand over: a main finding's
    /// brief (fork a fresh worktree from main, pull request back), or a
    /// branch finding's (fix it on that branch). Reads the record and field
    /// report off main.
    public func agentBrief(finding: Finding, branchFinding: Bool) async -> String {
        let db = database
        let pid = finding.scope.projectID
        let head = pid.flatMap { mainHeads[$0] }
        let target: FixBrief.Target
        if branchFinding {
            target = .currentBranch(mainRef: head?.ref ?? "main")
        } else {
            target = head.map { FixBrief.Target(head: $0, copied: true) } ?? .newWorktree(branch: "main", remote: "origin")
        }
        return await Self.offMain {
            let cve = finding.cveID.flatMap { db.summary(id: $0) }
            let report = finding.cveID.flatMap { db.fieldReport(cveID: $0) }
            let mode: SecurityFixMode = finding.noFix ? .mitigate : .fix
            return FixBrief.Pending(mode: mode, finding: finding, target: target).text(cve: cve, fieldReport: report)
        }
    }

    /// Fix with agent, by hand (caps don't apply). The agent's session id.
    public func startFix(findingID: String) async throws -> UUID {
        try await engine.startFix(findingID: findingID)
    }

    public func startMitigate(findingID: String) async throws -> UUID {
        try await engine.startMitigate(findingID: findingID)
    }

    /// `cve_fix_opened`: the agent's pull request into main.
    public func recordFixPR(findingID: String, url: String) async throws -> Finding {
        try await engine.recordFixPR(findingID: findingID, url: url)
    }

    /// The agent's terminal closed without a rescan closing the finding.
    public func clearAgent(findingID: String) async {
        await engine.clearAgent(findingID: findingID)
    }

    public func addWatchlistTerm(_ term: String) async {
        let db = database
        await Self.offMain { try? db.addWatchlistTerm(term) }
        changeCount += 1
    }

    public func removeWatchlistTerm(_ term: String) async {
        let db = database
        await Self.offMain { try? db.removeWatchlistTerm(term) }
        changeCount += 1
    }

    // MARK: Plumbing

    /// Runs `body` on a background thread (the database locks itself).
    nonisolated static func offMain<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .userInitiated) { body() }.value
    }
}
