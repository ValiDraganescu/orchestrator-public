import SwiftUI
import OrchestratorDatabases

/// The in-memory view state of one project's Databases item that
/// `DatabaseWorkspace` (navigation, shared with the agents' tools) doesn't
/// hold: the console runs, the table pages, the saved query editors, the
/// sheets, filters. One per project, so switching projects and back lands
/// where you were; never shared between projects.
@MainActor
final class DatabasesPageModel: ObservableObject {
    private static var models: [UUID: DatabasesPageModel] = [:]

    static func of(_ projectID: UUID) -> DatabasesPageModel {
        if let m = models[projectID] { return m }
        let m = DatabasesPageModel(projectID: projectID)
        models[projectID] = m
        return m
    }

    let projectID: UUID

    @Published var treeFilter = ""
    /// The connection sheet (new or edit), hoisted to the page.
    @Published var connectionSheet: ConnectionDraft?
    @Published var pendingDelete: DatabaseConnection?
    /// A `.env` / `.env.local` postgres URL in the project root.
    @Published var detected: DetectedURL?
    @Published var savedSearch = ""
    @Published var findingsFilter: FindingsFilter = .all
    @Published var copyFormat: FindingCopyFormat = .markdown
    @Published var selectedCaptureID: UUID?
    @Published var readiness: [UUID: [ReadinessCheck]] = [:]
    @Published var findingsMessage: String?
    @Published var toast: String?

    struct DetectedURL: Equatable {
        var file: String
        var variable: String
        var url: String
    }

    // Not published: each holder is an ObservableObject its own views observe.
    private var runs: [String: ConsoleRunModel] = [:]
    private var tables: [String: TableBrowseModel] = [:]
    private var editors: [String: SavedQueryEditor] = [:]
    /// Inbox items shown once, so one that ran (and left the published
    /// Inbox) still shows its result.
    var inboxSeen: [UUID: InboxItem] = [:]
    /// The first console was opened for this project.
    var seededConsole = false

    init(projectID: UUID) {
        self.projectID = projectID
    }

    /// The run state of a console tab (`console:<id>`), a saved query
    /// (`saved:<id>`) or an Inbox item (`inbox:<id>`).
    func run(_ key: String) -> ConsoleRunModel {
        if let r = runs[key] { return r }
        let r = ConsoleRunModel()
        runs[key] = r
        return r
    }

    func dropRun(_ key: String) {
        runs[key]?.cancelTask()
        runs[key] = nil
    }

    func table(_ connectionID: UUID, _ schema: String, _ name: String) -> TableBrowseModel {
        let key = "\(connectionID.uuidString):\(schema).\(name)"
        if let t = tables[key] { return t }
        let t = TableBrowseModel(connectionID: connectionID, schema: schema, name: name)
        tables[key] = t
        return t
    }

    func editor(for query: SavedQuery) -> SavedQueryEditor {
        if let e = editors[query.id] { return e }
        let e = SavedQueryEditor(query: query)
        editors[query.id] = e
        return e
    }

    func dropEditor(_ id: String) { editors[id] = nil }

    /// Opens a table's browse page, optionally filtered (following a
    /// foreign key).
    func openTable(_ workspace: DatabaseWorkspace, connectionID: UUID, schema: String, name: String, where filter: String? = nil) {
        let t = table(connectionID, schema, name)
        if let filter { t.apply(where: filter, orderBy: t.orderText) }
        workspace.selectedConnectionID = connectionID
        workspace.page = .table(connectionID: connectionID, schema: schema, name: name)
    }
}

/// The Findings page's filter chips.
enum FindingsFilter: String, CaseIterable {
    case all, queries, indexes, bloat, schema, readiness

    var title: String {
        switch self {
        case .all: return "All"
        case .queries: return "Queries"
        case .indexes: return "Indexes"
        case .bloat: return "Bloat"
        case .schema: return "Schema"
        case .readiness: return "Readiness"
        }
    }

    func includes(_ category: FindingCategory) -> Bool {
        switch self {
        case .all: return true
        case .queries: return category == .queries
        case .indexes: return category == .indexes
        case .bloat: return category == .bloat
        case .schema: return category == .schema || category == .stats
        case .readiness: return category == .readiness
        }
    }
}
