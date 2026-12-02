import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorSecurity

/// The Security tab's content column (the shared split view's detail,
/// `ContentView.layer(.security)`): the picked scope's list on the left,
/// the selected vulnerability's detail on the right. Rows and the detail
/// are loaded from `SecurityStore` off main, keyed on the scope / search /
/// selection and the store's `changeCount`, into the window's
/// `SecurityTabUIState` (so a hidden-then-shown tab paints at once).
struct SecurityScreen: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var terminals: TerminalStore
    @EnvironmentObject private var store: SecurityStore

    var body: some View {
        SecurityScreenBody(ui: state.security, store: store, terminals: terminals,
                           actions: SecurityActions.make(store: store, terminals: terminals, state: state))
    }
}

private struct SecurityScreenBody: View {
    @ObservedObject var ui: SecurityTabUIState
    @ObservedObject var store: SecurityStore
    @ObservedObject var terminals: TerminalStore
    let actions: SecurityActions
    @AppStorage("security.detailWidth") private var detailWidth: Double = 420
    /// The list + detail row's width: the detail gives way so the list
    /// keeps `listMinWidth` and the tab fits a 900pt window.
    @State private var rowWidth: CGFloat = 0
    private static let listMinWidth: CGFloat = 360

    /// What the rows depend on.
    private struct RowsKey: Equatable {
        var scope: SecurityScope
        var search: String
        var change: Int
    }

    private struct DetailKey: Equatable {
        var id: String?
        var change: Int
        var inFlight: Int
        var requested: Set<String>
    }

    /// The kept detail width, squeezed toward 220pt when the row can't also
    /// give the list its minimum.
    private var fittedDetailWidth: CGFloat {
        let room = rowWidth - Self.listMinWidth - AppShellTokens.paddingM
        return PaneFit.squeeze([CGFloat(detailWidth)], minimums: [220], into: rowWidth > 0 ? room : 0)[0]
    }

    var body: some View {
        let rows = ui.rowsScope == ui.scope ? ui.filtered(ui.rows) : []
        VStack(spacing: 0) {
            if let message = ui.errorMessage {
                SecurityErrorBanner(message: message) { ui.errorMessage = nil }
            }
            // The header and its filter bar sit on the window's ground; the
            // list and the detail are content sheets.
            HStack(spacing: AppShellTokens.paddingM) {
                VStack(spacing: 0) {
                    SecurityListHeader(ui: ui, scope: ui.scope, total: ui.rowsScope == ui.scope ? ui.rows.count : 0,
                                       shown: rows.count, projectName: projectName,
                                       counts: SeverityOrdering.counts((ui.rowsScope == ui.scope ? ui.searched(ui.rows) : []).map(\.severity)))
                    SecurityList(rows: rows, groupByPackage: ui.groupByPackage, selectedID: ui.selectedRowID,
                                 select: { ui.select($0) })
                        .contentSheet()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The detail is cards: they sit on the window's ground.
                detail
                    .frame(width: fittedDetailWidth)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
            .padding([.horizontal, .bottom], AppShellTokens.paddingM)
            // The list and the detail scroll under the floating dock.
            .scrollsUnderFloatingBars()
        }
        .overlay(alignment: .bottom) {
            if let toast = ui.toast {
                ActionToast(text: toast, icon: "checkmark.shield.fill")
                    .padding(.bottom, AppShellTokens.paddingXL)
            }
        }
        .onChange(of: ui.toast) { _, value in
            guard value != nil else { return }
            ActionToast.scheduleDismiss(after: 5, current: $ui.toast)
        }
        .task(id: RowsKey(scope: ui.scope, search: ui.search, change: store.changeCount)) { await loadRows() }
        .task(id: DetailKey(id: ui.selectedRowID, change: store.changeCount, inFlight: store.fieldReportsInFlight,
                            requested: ui.reportsRequested)) { await loadDetail() }
    }

    @ViewBuilder
    private var detail: some View {
        if let id = ui.selectedRowID, let detail = ui.detail, ui.detailID == id {
            SecurityDetailPane(detail: detail, actions: actions, budget: ui.budget)
        } else if let id = ui.selectedRowID {
            EmptyState(icon: "shield", iconSize: 36, iconColor: Color.secondary.opacity(0.5), title: id,
                       message: ui.detailID == id ? "This record is not in the local store." : "Loading the record…") {}
        } else {
            EmptyState(icon: "shield", iconSize: 40, iconColor: Color.secondary.opacity(0.5),
                       title: "Select a vulnerability",
                       message: "Its record, the checkouts it hits, the field report and where it came from show here.") {}
        }
    }

    private var projectName: String? {
        if case .project(let id) = ui.scope { return terminals.findRoot(id)?.displayTitle }
        return nil
    }

    private func loadRows() async {
        let scope = ui.scope
        let names = SecurityProjectNames(roots: terminals.roots)
        let hits = store.recentWatchlistHits
        let rows: [SecurityListRow]
        switch scope {
        case .feed(let view):
            rows = await store.feed(view: view, search: ui.search).map {
                SecurityListRow($0, projectName: names.projectName, watchlistTerms: view == .watchlist ? (hits[$0.cve.id] ?? []) : [])
            }
        case .project(let id):
            rows = await Self.scopeRows(store: store, names: names, search: ui.search) { $0.scope.projectID == id }
        case .thisMac:
            rows = await Self.scopeRows(store: store, names: names, search: ui.search) { $0.scope == .thisMac }
        }
        guard !Task.isCancelled else { return }
        ui.rows = rows
        ui.rowsScope = scope
    }

    /// A project's (or This Mac's) open vulnerabilities: the affecting
    /// feed narrowed to findings in that scope, plus its own findings whose
    /// CVE the feed left out (advisory-only), as rows.
    @MainActor
    private static func scopeRows(store: SecurityStore, names: SecurityProjectNames, search: String,
                                  in scope: @escaping @Sendable (Finding) -> Bool) async -> [SecurityListRow] {
        let feed = await store.feed(view: .affectingProjects, search: search)
        let db = store.database
        let findings = await Task.detached {
            (db.findings(status: .open) + db.findings(status: .fixing) + db.findings(status: .mitigated)).filter(scope)
        }.value
        let cveIDs = Set(findings.compactMap(\.cveID))
        var rows = feed.filter { cveIDs.contains($0.cve.id) }.map { row in
            var r = SecurityListRow(row, projectName: names.projectName)
            let mine = findings.filter { $0.cveID == row.cve.id }
            r.fixing = mine.contains { $0.status == .fixing }
            r.possible = mine.allSatisfy(\.possible)
            r.mitigated = !mine.isEmpty && mine.allSatisfy { $0.status == .mitigated }
            return r
        }
        let covered = Set(rows.map(\.id))
        for f in findings where f.cveID == nil && !covered.contains(f.vulnID) {
            let q = search.lowercased()
            if !q.isEmpty, !f.vulnID.lowercased().contains(q), !f.package.lowercased().contains(q) { continue }
            rows.append(SecurityListRow(id: f.vulnID, severity: nil, cvssScore: nil, isKEV: false, title: f.vulnID,
                                        packageLine: "\(f.ecosystem) · \(f.package) \(f.installed)" + (f.fixed.map { " → \($0)" } ?? ""),
                                        projects: [names.checkoutLabel(f.scope)], date: f.firstSeenAt,
                                        possible: f.possible, fixing: f.status == .fixing, mitigated: f.status == .mitigated))
        }
        return rows
    }

    private func loadDetail() async {
        guard let id = ui.selectedRowID else { return }
        let names = SecurityProjectNames(roots: terminals.roots)
        let running = ui.reportsRequested.contains(id)
        let detail = await store.cveDetail(id: id)
        let budget = await store.fieldReportBudget()
        guard !Task.isCancelled else { return }
        ui.budget = budget
        ui.detail = detail.map { SecurityDetailModel($0, names: names, reportRunning: running) }
        ui.detailID = id
    }
}

/// "Affecting my projects · 5 open · newest first", the group toggle,
/// and the severity filter + sort under them.
private struct SecurityListHeader: View {
    @ObservedObject var ui: SecurityTabUIState
    let scope: SecurityScope
    let total: Int
    let shown: Int
    let projectName: String?
    let counts: [SeverityBucket: Int]

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            HStack(spacing: AppShellTokens.paddingM) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).scaledFont(.headline)
                    Text(subtitle).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                }
                Spacer()
                Toggle("Group by package", isOn: $ui.groupByPackage)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
            }
            if total > 0 {
                SeverityFilterBar(buckets: $ui.severities, sort: $ui.sort, counts: counts)
            }
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingL)
    }

    private var title: String {
        switch scope {
        case .feed(let view): return view.title
        case .project: return projectName ?? "Project"
        case .thisMac: return "This Mac"
        }
    }

    private var subtitle: String {
        var count = "\(total) \(total == 1 ? "vulnerability" : "vulnerabilities")"
        if shown != total { count = "\(shown) of \(count) shown" }
        switch scope {
        case .feed(let view): return "\(count) · \(view.subtitle) · \(ui.sort.shortLabel)"
        case .project: return "\(count) · open in any checkout · \(ui.sort.shortLabel)"
        case .thisMac: return "\(count) · Nix · Homebrew · Docker · \(ui.sort.shortLabel)"
        }
    }
}

/// A failed store action, under the header until dismissed.
struct SecurityErrorBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).scaledFont(.system(size: 12)).lineLimit(2)
            Spacer()
            Button("Dismiss", action: dismiss).controlSize(.small)
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingS)
        .background(Color.orange.opacity(0.12), in: Rectangle())
    }
}
