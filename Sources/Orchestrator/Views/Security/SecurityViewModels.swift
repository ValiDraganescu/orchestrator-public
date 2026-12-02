import Foundation
import OrchestratorCore
import OrchestratorSecurity

// The small value types the Security views render (spec §9), built from
// `SecurityStore`'s query results (`SecurityFeedRow`, `SecurityCVEDetail`,
// `Finding`) plus the terminal store's project names. Leaf views take these
// and callbacks; the containers (`SecurityScreen`, `ProjectSecurityView`)
// load them in `.task(id:)` keyed on `SecurityStore.changeCount`.

extension SecuritySummary {
    /// The badge text: `KEV` when a known-exploited CVE is open, else the
    /// open count. Text, so the state isn't hue-only.
    var badgeText: String? {
        if kev > 0 { return "KEV" }
        return open > 0 ? "\(open)" : nil
    }
}

extension SecurityFeedView: Identifiable {
    public var id: String { rawValue }

    var icon: String {
        switch self {
        case .affectingProjects: return "exclamationmark.shield"
        case .kev: return "flame"
        case .watchlist: return "eye"
        case .recent24h: return "clock"
        case .ignored: return "eye.slash"
        }
    }

    /// The sidebar row's label (the store's `label` is the short form).
    var title: String {
        switch self {
        case .affectingProjects: return "Affecting my projects"
        case .kev: return "Known exploited (KEV)"
        case .watchlist: return "Watchlist matches"
        case .recent24h: return "All new · last 24 h"
        case .ignored: return "Ignored"
        }
    }

    /// The list header's second line.
    var subtitle: String {
        switch self {
        case .affectingProjects: return "open in a project"
        case .kev: return "CISA known exploited"
        case .watchlist: return "matched a watchlist term"
        case .recent24h: return "seen in the CVE List in the last 24 h"
        case .ignored: return "ignored with a reason"
        }
    }
}

/// One source's sync state for the toolbar chip.
struct SecuritySyncChip: Identifiable, Equatable, Sendable {
    var source: FeedSource
    var lastOKAt: Date?
    var error: String?
    var isSyncing = false
    /// Off in Settings: the chip is dimmed and says so.
    var enabled = true

    var id: FeedSource { source }

    init(source: FeedSource, lastOKAt: Date? = nil, error: String? = nil, isSyncing: Bool = false, enabled: Bool = true) {
        self.source = source
        self.lastOKAt = lastOKAt
        self.error = error
        self.isSyncing = isSyncing
        self.enabled = enabled
    }

    init(source: FeedSource, status: FeedStatus?, enabled: Bool) {
        self.init(source: source, lastOKAt: status?.lastOKAt, error: status?.lastError, isSyncing: status?.running ?? false, enabled: enabled)
    }

    var label: String {
        switch source {
        case .cveList: return "CVE List"
        case .kev: return "KEV"
        case .nvd: return "NVD"
        case .osv: return "OSV"
        case .epss: return "EPSS"
        case .thisMac: return "This Mac"
        case .releases: return "Releases"
        }
    }

    /// The toolbar's chips from the store's statuses and settings.
    static func chips(statuses: [FeedSource: FeedStatus], settings: SecuritySettings) -> [SecuritySyncChip] {
        FeedSource.allCases.map { source in
            let enabled: Bool
            switch source {
            case .cveList: enabled = settings.cveList.enabled
            case .kev: enabled = settings.kev.enabled
            case .nvd: enabled = settings.nvdEnabled
            case .osv: enabled = settings.osv.enabled
            case .epss: enabled = settings.epss.enabled
            case .thisMac: enabled = settings.thisMac.enabled
            case .releases: enabled = settings.releases.enabled
            }
            return SecuritySyncChip(source: source, status: statuses[source], enabled: enabled)
        }
    }
}

/// What the Security tab's sidebar has picked: a feed view, one project,
/// or this Mac's packages.
enum SecurityScope: Hashable, Sendable {
    case feed(SecurityFeedView)
    case project(UUID)
    case thisMac
}

/// One vulnerability in the list: the CVE once, with every project it hits
/// as a chip.
struct SecurityListRow: Identifiable, Equatable, Sendable {
    var id: String
    var severity: Severity?
    var cvssScore: Double?
    var isKEV: Bool
    var title: String
    /// "npm · undici 6.19.8 → 6.21.3", or the first line of the summary
    /// for a record that hits no inventory (watchlist, all new).
    var packageLine: String
    /// Project names (and "this Mac") with an open finding.
    var projects: [String]
    var date: Date
    var possible = false
    var fixing = false
    var ignored = false
    /// Every finding behind the row is mitigated in code.
    var mitigated = false

    var ordering: SeverityOrdering.Key {
        SeverityOrdering.Key(severity: severity, score: cvssScore, isKEV: isKEV, date: date, package: packageLine, id: id)
    }

    init(id: String, severity: Severity?, cvssScore: Double?, isKEV: Bool, title: String, packageLine: String,
         projects: [String], date: Date, possible: Bool = false, fixing: Bool = false, ignored: Bool = false, mitigated: Bool = false) {
        self.id = id
        self.severity = severity
        self.cvssScore = cvssScore
        self.isKEV = isKEV
        self.title = title
        self.packageLine = packageLine
        self.projects = projects
        self.date = date
        self.possible = possible
        self.fixing = fixing
        self.ignored = ignored
        self.mitigated = mitigated
    }

    /// From the store's feed row; `projectName` resolves ids to titles.
    init(_ row: SecurityFeedRow, projectName: (UUID) -> String?, watchlistTerms: [String] = []) {
        let cve = row.cve
        var projects = row.projectIDs.compactMap(projectName)
        if row.hitsThisMac { projects.append("this Mac") }
        var packageLine = row.packages.joined(separator: " · ")
        if packageLine.isEmpty {
            if !watchlistTerms.isEmpty {
                packageLine = "Watchlist · " + watchlistTerms.joined(separator: ", ")
            } else {
                packageLine = cve.assigner.map { "CNA \($0)" } ?? "No package match"
            }
            if cve.severity == nil { packageLine += " · CNA has not scored it yet" }
        }
        self.init(id: cve.id, severity: cve.severity, cvssScore: cve.cvssScore, isKEV: cve.isKEV,
                  title: cve.title.isEmpty ? SecurityListRow.firstLine(cve.summary) : cve.title,
                  packageLine: packageLine, projects: projects,
                  date: cve.publishedAt ?? cve.seenAt ?? cve.updatedAt ?? Date())
    }

    static func firstLine(_ text: String) -> String {
        let line = text.split(separator: "\n").first.map(String.init) ?? text
        return line.count > 120 ? String(line.prefix(118)) + "…" : line
    }
}

/// How a finding's checkout is named: "main", the worktree's branch, or
/// "this Mac". Resolved against the terminal store's roots.
@MainActor
struct SecurityProjectNames {
    let roots: [RootProject]

    init(roots: [RootProject]) { self.roots = roots }

    func root(_ id: UUID) -> RootProject? { roots.first { $0.id == id } }

    func projectName(_ id: UUID) -> String? { root(id)?.displayTitle }

    func checkoutLabel(_ scope: InventoryScope) -> String {
        switch scope {
        case .thisMac: return "this Mac"
        case .checkout(let projectID, let path):
            guard let root = root(projectID) else { return (path as NSString).lastPathComponent }
            if WorktreeTeamGrouping.normalize(root.cwd) == WorktreeTeamGrouping.normalize(path) { return "main" }
            if let wt = root.linkedWorktrees.first(where: { $0.path == path }) { return wt.branch ?? wt.name }
            return (path as NSString).lastPathComponent
        }
    }
}

/// One checkout's finding under "In your projects" in the detail pane.
struct SecurityCheckoutHit: Identifiable, Equatable, Sendable {
    /// The finding id.
    var id: String
    var projectID: UUID?
    var projectName: String
    /// "main" / "feat/billing" / "this Mac".
    var checkoutLabel: String
    /// "pnpm-lock.yaml · undici 6.19.8 → 6.21.3", or "nix profile · openssl 3.5.1".
    var whereLine: String
    /// "via next › undici (transitive)" / "direct dependency"; nil when unknown.
    var depLine: String?
    var status: FindingStatus
    var agentSessionID: UUID?
    var noFix: Bool
    var possible: Bool
    /// This Mac: the update command shown instead of Fix with agent.
    var updateCommand: String?
    /// The finding itself (Copy for agent builds its brief from it).
    var finding: Finding?

    var isThisMac: Bool { projectID == nil }

    init(id: String, projectID: UUID?, projectName: String, checkoutLabel: String, whereLine: String, depLine: String?,
         status: FindingStatus, agentSessionID: UUID? = nil, noFix: Bool, possible: Bool, updateCommand: String? = nil,
         finding: Finding? = nil) {
        self.id = id
        self.projectID = projectID
        self.projectName = projectName
        self.checkoutLabel = checkoutLabel
        self.whereLine = whereLine
        self.depLine = depLine
        self.status = status
        self.agentSessionID = agentSessionID
        self.noFix = noFix
        self.possible = possible
        self.updateCommand = updateCommand
        self.finding = finding
    }

    @MainActor
    init(_ f: Finding, names: SecurityProjectNames) {
        let projectID = f.scope.projectID
        var whereLine = "\(f.source) · \(f.package) \(f.installed)"
        if let fixed = f.fixed { whereLine += " → \(fixed)" }
        let depLine: String?
        if let dep = f.depPath, !dep.isEmpty {
            depLine = "via \(dep)" + (f.direct ? "" : " (transitive)")
        } else if f.direct {
            depLine = "direct dependency"
        } else {
            depLine = nil
        }
        self.init(id: f.id, projectID: projectID,
                  projectName: projectID.flatMap(names.projectName) ?? (projectID == nil ? "This Mac" : "Closed project"),
                  checkoutLabel: names.checkoutLabel(f.scope), whereLine: whereLine, depLine: depLine,
                  status: f.status, agentSessionID: f.agentSessionID, noFix: f.noFix, possible: f.possible,
                  updateCommand: projectID == nil ? SecurityCheckoutHit.updateCommand(f) : nil, finding: f)
    }

    /// `nix profile upgrade …` / `docker pull …` / `brew upgrade …`.
    static func updateCommand(_ f: Finding) -> String? {
        switch f.ecosystem {
        case .nix: return "nix profile upgrade \(f.package)"
        case .homebrew: return "brew upgrade \(f.package)"
        case .dockerImage: return "docker pull \(f.package)"
        default:
            if f.source.hasPrefix("docker image ") {
                return "docker pull \(f.source.dropFirst("docker image ".count)) · rebuild on a newer base"
            }
            return nil
        }
    }
}

/// One line of "Where it came from".
struct SecurityTimelineEvent: Identifiable, Equatable, Sendable {
    var id: String
    /// nil = not happened ("—"), e.g. NVD awaiting enrichment.
    var at: Date?
    var text: String

    init(id: String, at: Date?, text: String) {
        self.id = id
        self.at = at
        self.text = text
    }

    init(_ entry: SecurityCVEDetail.TimelineEntry) {
        var text = entry.kind.label
        if let note = entry.note, !note.isEmpty { text += " · \(note)" }
        self.init(id: entry.id, at: entry.date, text: text)
    }
}

/// The detail pane's field report section.
enum FieldReportState: Equatable, Sendable {
    /// Never asked; `reason` non-nil when it can't run now (Grok missing).
    case none(reason: String?)
    case running
    case ready(FieldReport)
}

/// Everything the detail pane shows for one vulnerability.
struct SecurityDetailModel: Equatable, Sendable {
    var cve: CVESummary
    var hits: [SecurityCheckoutHit]
    var fieldReport: FieldReportState
    var timeline: [SecurityTimelineEvent]
    /// Reference links, http/https only (`SecurityLinks.safe`).
    var references: [URL]
    /// What the CNA / OSV say is affected, one line each.
    var affectedLines: [String]

    init(cve: CVESummary, hits: [SecurityCheckoutHit], fieldReport: FieldReportState, timeline: [SecurityTimelineEvent],
         references: [URL], affectedLines: [String] = []) {
        self.cve = cve
        self.hits = hits
        self.fieldReport = fieldReport
        self.timeline = timeline
        self.references = references
        self.affectedLines = affectedLines
    }

    @MainActor
    init(_ detail: SecurityCVEDetail, names: SecurityProjectNames, reportRunning: Bool) {
        var timeline = detail.timeline.map(SecurityTimelineEvent.init)
        if detail.nvdCheckedAt == nil {
            timeline.append(SecurityTimelineEvent(id: "nvd-pending", at: nil, text: detail.summary.cvssScore == nil ? "NVD: Awaiting Enrichment" : "NVD: not checked"))
        }
        let report: FieldReportState
        if reportRunning { report = .running } else if let r = detail.fieldReport { report = .ready(r) } else { report = .none(reason: nil) }
        let hits = detail.findings
            .filter { $0.status != .fixed }
            .sorted { a, b in (a.scope.projectID == nil ? 1 : 0, a.firstSeenAt) < (b.scope.projectID == nil ? 1 : 0, b.firstSeenAt) }
            .map { SecurityCheckoutHit($0, names: names) }
        self.init(cve: detail.summary, hits: hits, fieldReport: report, timeline: timeline,
                  references: SecurityLinks.safe(detail.summary.references),
                  affectedLines: detail.affected.compactMap(SecurityDetailModel.affectedLine))
    }

    /// "npm · undici < 6.21.3 (OSV)".
    static func affectedLine(_ a: AffectedPackage) -> String? {
        let name = a.package ?? a.product.map { product in a.vendor.map { "\($0) \(product)" } ?? product }
        guard let name else { return nil }
        var parts: [String] = []
        if let eco = a.ecosystem { parts.append(eco.rawValue) }
        parts.append(name)
        if !a.fixedVersions.isEmpty { parts.append("fixed in \(a.fixedVersions.joined(separator: ", "))") }
        else if !a.versions.isEmpty { parts.append("versions \(a.versions.prefix(3).joined(separator: ", "))\(a.versions.count > 3 ? "…" : "")") }
        return parts.joined(separator: " · ") + " (\(a.source.rawValue.uppercased()))"
    }
}

/// Every action a Security view can ask for. Built once per screen by
/// `SecurityActions.make` over the store and the window's `AppState`; the
/// leaf views only call closures.
struct SecurityActions {
    var syncNow: () -> Void = {}
    /// Rescan one project's checkouts (nil = this Mac).
    var rescan: (UUID?) -> Void = { _ in }
    var fixWithAgent: (_ findingID: String) -> Void = { _ in }
    var mitigateWithAgent: (_ findingID: String) -> Void = { _ in }
    var openAgent: (_ sessionID: UUID) -> Void = { _ in }
    /// Copy the finding's brief for an agent: a main finding's (fork from
    /// main, pull request back), or with `branch` a checkout's (fix it on
    /// that branch).
    var copyForAgent: (_ finding: Finding, _ branch: Bool) -> Void = { _, _ in }
    /// The same brief, as a `task` into that agent's channel.
    var sendToAgent: (_ finding: Finding, _ sessionID: UUID, _ branch: Bool) -> Void = { _, _, _ in }
    /// Open a link (the fix's pull request) in the browser.
    var openURL: (_ url: URL) -> Void = { _ in }
    /// Reveal the finding in Project ▸ Library ▸ Security.
    var openInProject: (_ findingID: String, _ projectID: UUID?) -> Void = { _, _ in }
    /// Run (or refresh) the field report for a CVE.
    var fieldReport: (_ cveID: String, _ refresh: Bool) -> Void = { _, _ in }
    /// Open the Ignore… sheet for a finding.
    var ignore: (SecurityIgnoreTarget) -> Void = { _ in }
    var unignore: (_ findingID: String) -> Void = { _ in }
    var addWatchlistTerm: (String) -> Void = { _ in }
    var removeWatchlistTerm: (String) -> Void = { _ in }
    /// The Outdated view: copy the upgrade brief, spawn an upgrade agent,
    /// ask the registries again.
    var copyUpgrade: (_ projectID: UUID, _ packages: [OutdatedPackage]) -> Void = { _, _ in }
    var upgradeWithAgent: (_ projectID: UUID, _ packages: [OutdatedPackage]) -> Void = { _, _ in }
    var checkReleases: (_ projectID: UUID, _ mainCheckout: String) -> Void = { _, _ in }

    static let noop = SecurityActions()
}

/// Target of the hoisted Ignore… sheet (`AppState.securityIgnoreTarget`).
struct SecurityIgnoreTarget: Identifiable, Equatable {
    var findingID: String
    /// "undici 6.19.8 · CVE-2026-10421"
    var title: String
    var projectName: String

    var id: String { findingID }
}

/// Target of the hoisted over-budget prompt (`AppState.securityBudgetPrompt`):
/// an on-demand field report that would exceed today's budget asks first.
struct SecurityBudgetPrompt: Identifiable, Equatable {
    var cveID: String
    var spentTodayUSD: Double
    var dailyUSD: Double
    var estimateUSD: Double

    var id: String { cveID }
}

enum SecurityLinks {
    /// Only web links are rendered as links: a field report is untrusted
    /// web content and a CVE reference can be anything.
    static func safe(_ raw: String) -> URL? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host != nil else { return nil }
        return url
    }

    static func safe(_ raws: [String]) -> [URL] {
        var seen = Set<String>()
        return raws.compactMap(safe).filter { seen.insert($0.absoluteString).inserted }
    }

    /// "x.com/user/status/…" / "github.com/…" for a link's label.
    static func label(_ url: URL) -> String {
        let host = (url.host ?? "").replacingOccurrences(of: "www.", with: "")
        let path = url.path
        if host == "x.com" || host == "twitter.com" {
            let parts = path.split(separator: "/")
            if parts.count >= 3, parts[1] == "status" { return "x.com/\(parts[0])/status/…" }
        }
        if path.count > 1 {
            return host + (path.count > 24 ? String(path.prefix(22)) + "…" : path)
        }
        return host
    }
}
