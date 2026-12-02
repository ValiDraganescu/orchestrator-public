import Foundation

/// The Library pages of the project docs. The Project tree is listed only for a project whose
/// profile names a `tree` module (`ProjectTreeStore.hasModule`).
public enum ProjectDocsPage: String, CaseIterable, Sendable {
    case features, knowledge, issues, tree

    public var title: String {
        switch self {
        case .features: return "Features"
        case .knowledge: return "Knowledge"
        case .issues: return "Issues"
        case .tree: return "Project tree"
        }
    }
}

/// The colours a docs page is shown in: the app's, or pinned (`data-theme` on `<html>`).
public enum DocsTheme: String, CaseIterable, Sendable {
    case system, light, dark
}

/// The width a design screen is laid out at.
public enum DocsContentWidth: Int, CaseIterable, Sendable {
    /// The pane's own width.
    case fill = 0
    case desktop = 1440
    case laptop = 1280
    case phone = 390

    /// The fixed width in points; nil fills the pane.
    public var points: CGFloat? { self == .fill ? nil : CGFloat(rawValue) }
    public var label: String { self == .fill ? "Fit" : String(rawValue) }
}

/// The order the Issues table is shown in.
public enum IssueSort: String, CaseIterable, Sendable {
    /// As the file lists them (most severe first, by the tracker's own rule).
    case table
    case idAscending, idDescending
    /// Major first.
    case severityDescending
    /// Note first.
    case severityAscending
}

/// The period the Analytics page of Library ▸ Knowledge reports on.
public enum KnowledgeAnalyticsPeriod: Int, CaseIterable, Sendable {
    case week = 7
    case month = 30
    case all = 0

    public var label: String {
        switch self {
        case .week: return "7 days"
        case .month: return "30 days"
        case .all: return "All"
        }
    }

    public var report: KnowledgeUsageReport.Period { self == .all ? .all : .days(rawValue) }
}

/// The tables of the Analytics page.
public enum KnowledgeAnalyticsTable: String, CaseIterable, Sendable {
    case documents, searches, agents
    /// The homework check's nudges (feature `homework-check`, D13).
    case nudges

    public var title: String {
        switch self {
        case .documents: return "Documents"
        case .searches: return "Searches"
        case .agents: return "Agents"
        case .nudges: return "Nudges"
        }
    }
}

/// The one agent the Nudges table is narrowed to (Show Nudges, the Agents table's Nudges column).
public struct KnowledgeAnalyticsAgent: Equatable, Sendable {
    public var session: UUID
    /// Its name as the operator saw it, for the filter's chip.
    public var name: String

    public init(session: UUID, name: String) {
        self.session = session
        self.name = name
    }
}

/// The column an Analytics table is sorted by (`KnowledgeAnalyticsColumn.rawValue` in the app
/// target) and the direction.
public struct KnowledgeAnalyticsSort: Equatable, Sendable {
    public var column: String
    public var ascending: Bool

    public init(column: String, ascending: Bool) {
        self.column = column
        self.ascending = ascending
    }
}

/// Where the operator was inside one project's docs pages: the picked feature and its tab, the
/// picked knowledge document, the Issues filters. One per project (`ProjectDocsStore.navigation(for:)`),
/// so leaving a project and coming back lands on the same thing ("Navigation state belongs to the
/// place"). In memory; it lasts until the app quits.
@MainActor
public final class ProjectDocsNavigation: ObservableObject {
    // MARK: Features

    /// The picked feature folder; nil shows the first one.
    @Published public var featureID: String?
    /// Each feature's picked tab (`FeatureTab.id`), by feature id.
    @Published public var featureTabs: [String: String] = [:]
    /// Each feature's picked design screen (`DesignScreen.file`), by feature id.
    @Published public var designScreens: [String: String] = [:]
    /// A file of the feature that is not a tab (`verified/v5.md`), opened by a link; shown
    /// until a tab is picked. By feature id, as a path inside the feature folder.
    @Published public var featureFiles: [String: String] = [:]
    /// The width design screens are laid out at.
    @Published public var designWidth: DocsContentWidth = .fill
    /// The colours HTML pages (design, how it works) are shown in.
    @Published public var pageTheme: DocsTheme = .system
    /// Whether features whose status starts with "Done" are listed.
    @Published public var showsDoneFeatures = true
    /// The text the feature list is narrowed by.
    @Published public var featureQuery = ""
    /// Each feature's picked thread of `resolved-issues.md` (`IssueThread.id`), by feature id.
    @Published public var featureThreads: [String: String] = [:]
    /// Comment mode: a click on the page starts a comment instead of following it.
    @Published public var commentMode = false
    /// Whether the Comments panel is open.
    @Published public var showsComments = false
    /// Whether the panel lists the resolved comments too.
    @Published public var showsResolvedComments = false
    /// A comment of the picked feature (`c3`) to show on its page: the Features page switches to
    /// its tab, scrolls to what it points at, flashes it, and clears this.
    @Published public var commentToShow: String?
    /// Whether the feature list is open over the page, when the pane is too narrow to keep it beside.
    @Published public var showsFeatureList = false

    // MARK: Knowledge

    /// The open document; nil shows the list.
    @Published public var knowledgeSlug: String?
    @Published public var knowledgeQuery = ""
    /// The areas whose documents are folded away in the list.
    @Published public var collapsedKnowledgeAreas: Set<String> = []
    /// The Problems view is shown in place of the document.
    @Published public var showsKnowledgeProblems = false
    /// The Analytics page is shown in place of the document.
    @Published public var showsKnowledgeAnalytics = false
    /// The period the Analytics page reports on.
    @Published public var analyticsPeriod: KnowledgeAnalyticsPeriod = .month
    /// The table on show on the Analytics page.
    @Published public var analyticsTable: KnowledgeAnalyticsTable = .documents
    /// The tables that show only their problems (never opened, found nothing, edited without reading).
    @Published public var analyticsProblemsOnly: Set<KnowledgeAnalyticsTable> = []
    /// Each table's sort; none is the report's order.
    @Published public var analyticsSorts: [KnowledgeAnalyticsTable: KnowledgeAnalyticsSort] = [:]
    /// How many rows each table shows beyond the first ten ("Show 10 more").
    @Published public var analyticsExtraRows: [KnowledgeAnalyticsTable: Int] = [:]
    /// The agent the Nudges table is narrowed to; nil lists every agent's.
    @Published public var analyticsNudgeAgent: KnowledgeAnalyticsAgent?
    /// The Nudges row that is open (`HomeworkNudgeRecord.id`).
    @Published public var analyticsOpenNudge: Int64?

    // MARK: Issues

    /// The tag filter (`severity:major`, …): OR within a group, AND across groups.
    @Published public var issueTags: [String] = []
    /// The archive's own tag filter, so a filter on the open rows never hides the closed ones.
    @Published public var archiveIssueTags: [String] = []
    @Published public var issueSort: IssueSort = .table
    @Published public var issueQuery = ""
    /// Open rows, or the archive.
    @Published public var showsIssueArchive = false
    /// The row whose thread is open.
    @Published public var issueID: String?

    // MARK: Project tree

    /// The text the pages are narrowed by (a path, a source file, a feature).
    @Published public var treeQuery = ""
    /// The groups opened or folded against their default (`ProjectTreeGroup.id`).
    @Published public var toggledTreeGroups: Set<String> = []
    /// The picked page (`ProjectTreeRoute.id`): its row shows the whole source path and every feature.
    @Published public var treePageID: String?

    // MARK: Links

    /// The heading a followed link pointed at, for the page that shows the file to scroll to.
    /// The page clears it once used (`takeAnchor`).
    @Published public var pendingAnchor: String?

    public init() {}

    /// The picked tab of a feature; nil when none was picked.
    public func tab(of feature: String) -> String? { featureTabs[feature] }

    /// Picks a tab; a file opened by a link gives way to it.
    public func pick(tab: String, of feature: String) {
        featureTabs[feature] = tab
        featureFiles[feature] = nil
    }

    /// Shows a knowledge document: Problems and Analytics give way to it.
    public func showKnowledge(document slug: String) {
        pendingAnchor = nil
        knowledgeSlug = slug
        if showsKnowledgeProblems { showsKnowledgeProblems = false }
        if showsKnowledgeAnalytics { showsKnowledgeAnalytics = false }
    }

    /// Shows or leaves the Problems view; the Analytics page gives way to it.
    public func toggleKnowledgeProblems() {
        showsKnowledgeProblems.toggle()
        if showsKnowledgeAnalytics { showsKnowledgeAnalytics = false }
    }

    /// Shows or leaves the Analytics page; the Problems view gives way to it.
    public func toggleKnowledgeAnalytics() {
        showsKnowledgeAnalytics.toggle()
        if showsKnowledgeProblems { showsKnowledgeProblems = false }
    }

    /// Shows one Analytics table with only its problems, in the report's order (a card's link).
    public func showAnalyticsProblems(of table: KnowledgeAnalyticsTable) {
        analyticsTable = table
        analyticsProblemsOnly.insert(table)
        analyticsSorts[table] = nil
        analyticsExtraRows[table] = nil
    }

    /// Shows the Analytics page on one agent's nudges, newest first (Show Nudges, the Agents
    /// table's column). The rest of the page (its period, other tables' picks) stays as it was.
    public func showAnalyticsNudges(of agent: KnowledgeAnalyticsAgent) {
        if !showsKnowledgeAnalytics { showsKnowledgeAnalytics = true }
        if showsKnowledgeProblems { showsKnowledgeProblems = false }
        analyticsTable = .nudges
        analyticsNudgeAgent = agent
        analyticsProblemsOnly.remove(.nudges)
        analyticsSorts[.nudges] = nil
        analyticsExtraRows[.nudges] = nil
        analyticsOpenNudge = nil
    }

    /// A click on a column header: sorts by it, a second click flips the order, a third goes
    /// back to the report's order. `ascendingFirst`: the order the first click gives.
    public func cycleAnalyticsSort(of table: KnowledgeAnalyticsTable, column: String, ascendingFirst: Bool) {
        if let sort = analyticsSorts[table], sort.column == column {
            analyticsSorts[table] = sort.ascending == ascendingFirst ? KnowledgeAnalyticsSort(column: column, ascending: !ascendingFirst) : nil
        } else {
            analyticsSorts[table] = KnowledgeAnalyticsSort(column: column, ascending: ascendingFirst)
        }
    }

    /// The pending anchor, once.
    public func takeAnchor() -> String? {
        defer { if pendingAnchor != nil { pendingAnchor = nil } }
        return pendingAnchor
    }

    /// Points the navigation at what a link names, and says which page shows it; nil when the
    /// link leaves the docs (the caller opens the file some other way). `folder` is the docs
    /// folder relative to the main checkout.
    @discardableResult
    public func open(_ link: DocsLink, folder: String) -> ProjectDocsPage? {
        switch link.target(folder: folder) {
        case .feature(let id, let file):
            featureID = id
            if !file.isEmpty {
                if let tab = Self.tab(forFile: file) {
                    pick(tab: tab, of: id)
                    if tab == "design" { designScreens[id] = file }
                    // `resolved-issues.md#<id>` lands on that thread.
                    if tab == "issues", let anchor = link.anchor, !anchor.isEmpty { featureThreads[id] = anchor.lowercased() }
                } else {
                    featureFiles[id] = file
                }
            }
            pendingAnchor = link.anchor
            return .features
        case .knowledge(let slug):
            knowledgeSlug = slug
            if slug != nil {
                showsKnowledgeProblems = false
                showsKnowledgeAnalytics = false
            }
            pendingAnchor = link.anchor
            return .knowledge
        case .issues(let file):
            showsIssueArchive = file == IssueTracker.archiveFile
            if file == IssueTracker.threadsFile, let anchor = link.anchor { issueID = anchor }
            pendingAnchor = link.anchor
            return .issues
        case .other:
            return nil
        }
    }

    /// The tab that shows a file of a feature folder (`FeatureTab.id`); nil for a file no tab shows.
    public nonisolated static func tab(forFile file: String) -> String? {
        switch file {
        case "feature.md": return "info"
        case "how-it-works.html": return "how"
        case "decisions.md": return "decisions"
        case "security.md": return "security"
        case "tasks.md": return "tasks"
        case "resolved-issues.md": return "issues"
        default:
            if file.hasPrefix("design/"), file.hasSuffix(".html"), !file.dropFirst(7).contains("/") { return "design" }
            if !file.contains("/"), file.hasSuffix(".md") { return String(file.dropLast(3)) }
            return nil
        }
    }
}
