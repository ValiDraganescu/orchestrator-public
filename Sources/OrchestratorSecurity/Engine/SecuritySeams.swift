import Foundation

// The seams between the engine and the rest of the app. The engine never
// imports the app, the terminal store or the inventory scanner: the app
// hands it one implementation of each of these and the tests hand it
// fakes.

// MARK: Projects

/// One project as the app sees it: its id, display name, its pinned
/// default branch and every checkout (the main checkout first, then the
/// worktrees). The report is the default branch's, read from git through
/// the main checkout; every checkout gets a branch delta against it.
public struct SecurityProject: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// Normalized paths, no trailing slash; main first.
    public var checkouts: [String]
    /// `RootProject.defaultBranch`; nil = the remote's HEAD, else main / master.
    public var defaultBranch: String?
    /// Starred projects are scanned on their own (main syncs, branch
    /// deltas on lockfile changes), alert, and get automatic fix agents.
    /// The rest are scanned only by hand (Rescan) and stay silent.
    public var autoScan: Bool

    public init(id: UUID, name: String, checkouts: [String], defaultBranch: String? = nil, autoScan: Bool = true) {
        self.id = id
        self.name = name
        self.checkouts = checkouts
        self.defaultBranch = defaultBranch
        self.autoScan = autoScan
    }

    public var mainCheckout: String? { checkouts.first }
}

/// Where the engine asks for the current projects. The app's store pushes
/// the list into a `PushedProjects` whenever the project tree changes.
public protocol SecurityProjectsProviding: Sendable {
    func projects() async -> [SecurityProject]
}

/// The default provider: a list the app replaces (`setProjects`).
public actor PushedProjects: SecurityProjectsProviding {
    private var current: [SecurityProject]

    public init(_ projects: [SecurityProject] = []) { current = projects }

    public func projects() -> [SecurityProject] { current }

    public func set(_ projects: [SecurityProject]) { current = projects }
}

// MARK: Inventory

/// What one scan of a scope produced: the rows, the sources it read (a
/// lockfile that parsed to nothing still counts) and what it could not
/// read, shown in the scope's header and the Doctor.
public struct InventoryScan: Sendable, Equatable {
    public var items: [InventoryItem]
    public var sources: [ScannedSource]
    public var problems: [ScanProblem]
    /// The checkout's `.orchestrator/security-mitigations.json` entries.
    public var mitigations: [Mitigation]

    public init(items: [InventoryItem], sources: [ScannedSource]? = nil, problems: [ScanProblem] = [], mitigations: [Mitigation] = []) {
        self.items = items
        self.problems = problems
        self.sources = sources ?? Self.sources(from: items)
        self.mitigations = mitigations
    }

    /// One entry per source the items came from, kind = the ecosystem.
    public static func sources(from items: [InventoryItem]) -> [ScannedSource] {
        var counts: [String: Int] = [:]
        var kinds: [String: String] = [:]
        var order: [String] = []
        for item in items {
            if counts[item.source] == nil {
                order.append(item.source)
                kinds[item.source] = item.ecosystem.rawValue
            }
            counts[item.source, default: 0] += 1
        }
        return order.map { ScannedSource(source: $0, kind: kinds[$0] ?? "", count: counts[$0] ?? 0) }
    }
}

/// The inventory scanner (lockfiles, Docker files, Nix, Homebrew, local
/// images). Built by another part; the engine only calls it.
public protocol InventoryProviding: Sendable {
    /// Every item of one checkout; `scope` of each item is
    /// `.checkout(projectID, checkoutPath)`.
    func scan(projectID: UUID, checkoutPath: String) async -> InventoryScan
    /// The Nix profile, Homebrew and local Docker images; items scoped `.thisMac`.
    func scanThisMac() async -> InventoryScan
    /// Watch the given checkouts for lockfile / Dockerfile changes and call
    /// `onChange` with the checkout path (already debounced). Replaces any
    /// earlier watch.
    func watch(checkouts: [String], onChange: @escaping @Sendable (String) -> Void)
    func stopWatching()
    /// The project's main branch in the repository of `repo` (`MainBranch.resolve`),
    /// fetched first when `fetch`.
    func mainHead(projectID: UUID, repo: String, pinned: String?, fetch: Bool) async -> MainBranchHead
    /// Every item of `commit` (read from git, never the disk), scoped
    /// `.checkout(projectID, checkoutPath)`.
    func scan(projectID: UUID, checkoutPath: String, commit: String) async -> InventoryScan
    /// What a checkout's working tree changes against where its HEAD forked
    /// from `mainCommit` (`DependencyChanges.workingTree` over `git merge-base`).
    func checkoutChanges(checkout: String, mainCommit: String) async throws -> CheckoutChanges
}

/// A checkout's dependency changes against the main branch.
public struct CheckoutChanges: Sendable {
    public var set: DependencyChangeSet
    /// The checkout's branch (nil when detached).
    public var branch: String?

    public init(set: DependencyChangeSet, branch: String?) {
        self.set = set
        self.branch = branch
    }
}

extension InventoryProviding {
    /// Without git: no main branch, the main checkout's disk is the report.
    public func mainHead(projectID: UUID, repo: String, pinned: String?, fetch: Bool) async -> MainBranchHead {
        MainBranchHead(projectID: projectID, branch: pinned ?? "main")
    }

    public func scan(projectID: UUID, checkoutPath: String, commit: String) async -> InventoryScan {
        await scan(projectID: projectID, checkoutPath: checkoutPath)
    }

    public func checkoutChanges(checkout: String, mainCommit: String) async throws -> CheckoutChanges {
        throw LockfileParseError("branch deltas need git")
    }
}

// MARK: Pull requests

public enum PullRequestState: String, Sendable, Equatable {
    case open, merged, closed
}

/// Where the engine asks what became of a fix agent's pull request (a
/// closed one sends the finding back to `open`). The app uses `gh`.
public protocol PullRequestStateChecking: Sendable {
    /// nil when it can't tell (no `gh`, offline, not a pull request URL).
    func state(url: String) async -> PullRequestState?
}

// MARK: Alerts

/// Ordered: a later level is louder. `badge` is never delivered through
/// the sink (the summaries carry it); the sink gets `notification` and
/// `phone`.
public enum SecurityAlertLevel: String, Codable, Sendable, Comparable, CaseIterable {
    case badge, notification, phone

    private var rank: Int {
        switch self {
        case .badge: return 0
        case .notification: return 1
        case .phone: return 2
        }
    }
    public static func < (a: SecurityAlertLevel, b: SecurityAlertLevel) -> Bool { a.rank < b.rank }
}

/// One alert the app shows: a Mac notification or a phone alarm.
public struct SecurityAlert: Sendable, Equatable {
    public var level: SecurityAlertLevel
    public var project: SecurityProject?
    public var finding: Finding
    public var cve: CVESummary?
    /// The agent session the engine started on it (spec §11 "Agent started
    /// on it"), nil when none.
    public var autoFixSession: UUID?
    /// A digest: this alert stands for `finding` plus this many more of the
    /// project's findings on CVEs that were already old when first seen
    /// (a first scan, a new lockfile), so they arrive as one notification.
    public var alsoCount: Int

    public init(level: SecurityAlertLevel, project: SecurityProject?, finding: Finding, cve: CVESummary?,
                autoFixSession: UUID? = nil, alsoCount: Int = 0) {
        self.level = level
        self.project = project
        self.finding = finding
        self.cve = cve
        self.autoFixSession = autoFixSession
        self.alsoCount = alsoCount
    }

    public var autoFixStarted: Bool { autoFixSession != nil }
}

public protocol SecurityAlertSink: Sendable {
    func deliver(_ alert: SecurityAlert) async
    /// A checkout's working tree started bringing in vulnerabilities its
    /// last check didn't have (a lockfile change in a worktree).
    func deliverBranch(_ alert: BranchAlert) async
    /// Registries published newer versions of a project's dependencies.
    func deliverReleases(_ alert: ReleaseAlert) async
}

extension SecurityAlertSink {
    public func deliverBranch(_ alert: BranchAlert) async {}
    public func deliverReleases(_ alert: ReleaseAlert) async {}
}

/// New releases of a starred project's direct dependencies, found by one
/// registry pass: one digest per project.
public struct ReleaseAlert: Sendable, Equatable {
    public var project: SecurityProject
    /// The installed versions they leave behind, biggest step first.
    public var packages: [OutdatedPackage]

    public init(project: SecurityProject, packages: [OutdatedPackage]) {
        self.project = project
        self.packages = packages
    }
}

/// New vulnerabilities a checkout's dependency changes bring in.
public struct BranchAlert: Sendable, Equatable {
    public var project: SecurityProject?
    public var delta: CheckoutDelta
    /// The findings that were not in the checkout's previous delta.
    public var new: [Finding]
    public var cves: [String: CVESummary]
    /// Worth a Mac notification: one of them is KEV, Critical or High.
    public var notify: Bool

    public init(project: SecurityProject?, delta: CheckoutDelta, new: [Finding], cves: [String: CVESummary], notify: Bool) {
        self.project = project
        self.delta = delta
        self.new = new
        self.cves = cves
        self.notify = notify
    }
}

// MARK: Fix with agent

public enum SecurityFixMode: String, Codable, Sendable {
    /// Bump to the fixed version (`FixBrief.fix`).
    case fix
    /// No fixed version is known: apply the advisories' mitigation
    /// (`FixBrief.mitigate`).
    case mitigate
}

/// Creates the worktree from the project's main branch and spawns the
/// agent (spec §11 steps 1–2); the app does it through `Worktrees` +
/// `TerminalStore.addClaudeChild`. Returns the agent's session id.
public protocol SecurityFixLauncher: Sendable {
    func launch(finding: Finding, cve: CVESummary?, brief: String, mode: SecurityFixMode, base: MainBranchHead) async throws -> UUID
    /// Upgrade with agent (the Outdated view): the same worktree-from-main
    /// spawn, for a dependency upgrade rather than a finding. `hint` names
    /// the worktree, `title` the terminal.
    func launchUpgrade(projectID: UUID, brief: String, hint: String, title: String, base: MainBranchHead) async throws -> UUID
}

extension SecurityFixLauncher {
    public func launchUpgrade(projectID: UUID, brief: String, hint: String, title: String, base: MainBranchHead) async throws -> UUID {
        throw UpgradeLaunchUnsupported()
    }
}

public struct UpgradeLaunchUnsupported: LocalizedError {
    public init() {}
    public var errorDescription: String? { "Upgrade with agent is not available here" }
}

// MARK: Engine → store

/// One source's sync chip.
public struct FeedStatus: Sendable, Equatable {
    public var lastOKAt: Date?
    public var lastError: String?
    public var nextDueAt: Date?
    public var running: Bool

    public init(lastOKAt: Date? = nil, lastError: String? = nil, nextDueAt: Date? = nil, running: Bool = false) {
        self.lastOKAt = lastOKAt
        self.lastError = lastError
        self.nextDueAt = nextDueAt
        self.running = running
    }

    public init(_ state: FeedState?, running: Bool = false) {
        self.init(lastOKAt: state?.lastOKAt, lastError: state?.lastError, nextDueAt: state?.nextDueAt, running: running)
    }
}

/// What the engine tells the store. The store only re-reads the database
/// on these; nothing in the engine touches published state.
public enum SecurityEngineEvent: Sendable {
    case feedStatus(FeedSource, FeedStatus)
    /// Findings were inserted, closed, ignored or changed status anywhere.
    case findingsChanged
    /// A scope's inventory was replaced, with the scan's problems.
    case inventoryChanged(InventoryScope, problems: [ScanProblem])
    case fieldReportsInFlight(Int)
    /// A record matched watchlist terms in a CVE List pass.
    case watchlistHit(cveID: String, terms: [String])
    /// A scope's scan moved to `phase`; nil when it ended.
    case scanning(InventoryScope, ScanPhase?)
    /// A project's main branch was resolved, fetched or scanned.
    case mainHeadChanged(MainBranchHead)
    /// A checkout's branch delta was recomputed (nil: it went away).
    case checkoutDelta(path: String, CheckoutDelta?)
}

/// Where a scope's scan is, for the "scanning…" line and the disabled
/// Rescan button.
public enum ScanPhase: Equatable, Sendable {
    /// Reading lockfiles, Dockerfiles, images, profiles.
    case reading
    /// Asking OSV and the store about the rows that changed.
    case matching(packages: Int)

    public var label: String {
        switch self {
        case .reading: return "reading lockfiles…"
        case .matching(let n): return n == 1 ? "matching 1 package…" : "matching \(n) packages…"
        }
    }
}
