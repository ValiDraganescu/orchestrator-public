import Foundation
import OrchestratorSecurity

/// The Security tab's navigation and loaded data in one window
/// (`AppState.security`): the picked scope, the selected row per scope
/// (coming back to a feed view lands on the row you left), the search text,
/// the list filters, and the rows / detail / counts the containers loaded
/// from `SecurityStore` (kept here so the tab shows at once when it comes
/// back from hidden).
@MainActor
final class SecurityTabUIState: ObservableObject {
    @Published var scope: SecurityScope = .feed(.affectingProjects)
    @Published private(set) var selectedRows: [SecurityScope: String] = [:]
    @Published var search = ""
    /// Severity bands shown (empty = all) and the list's order.
    @Published var severities: Set<SeverityBucket> = []
    @Published var sort: SeveritySort = .newest
    @Published var groupByPackage = false
    @Published var feedExpanded = true
    @Published var projectsExpanded = true
    @Published var watchlistExpanded = true

    // Loaded from the store (`SecurityScreen` / `SecuritySidebar` tasks).
    @Published var rows: [SecurityListRow] = []
    @Published var rowsScope: SecurityScope?
    @Published var detail: SecurityDetailModel?
    @Published var detailID: String?
    @Published var feedCounts: [SecurityFeedView: Int] = [:]
    @Published var watchlist: [String] = []
    @Published var budget: FieldReports.Budget?
    /// CVEs whose field report this window asked for and is waiting on.
    @Published var reportsRequested: Set<String> = []
    /// A failed action, shown under the header until dismissed.
    @Published var errorMessage: String?
    /// A one-shot acknowledgement (Rescan's summary, "Brief copied"),
    /// shown as an `ActionToast` and cleared after a few seconds.
    @Published var toast: String?

    var selectedRowID: String? {
        get { selectedRows[scope] }
        set { selectedRows[scope] = newValue }
    }

    func select(_ id: String?) { selectedRows[scope] = id }

    /// The rows after the search, then the severity filter and the sort.
    /// A row that is hidden by either widens the filter rather than
    /// dropping the selection (navigation rule).
    func filtered(_ rows: [SecurityListRow]) -> [SecurityListRow] {
        SeverityOrdering.arrange(searched(rows), buckets: severities, sort: sort, keep: selectedRowID, key: \.ordering)
    }

    /// The rows the search keeps (what the severity counts are over).
    func searched(_ rows: [SecurityListRow]) -> [SecurityListRow] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return rows }
        return rows.filter { row in
            if row.id == selectedRowID { return true }
            return row.id.lowercased().contains(q) || row.title.lowercased().contains(q)
                || row.packageLine.lowercased().contains(q)
                || row.projects.contains { $0.lowercased().contains(q) }
        }
    }
}
