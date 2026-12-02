import SwiftUI
import OrchestratorCore
import OrchestratorDatabases
import OrchestratorUI

/// Screen 4: the Inbox (SQL agents wrote for you, from any chat) first, then
/// the project's saved queries by folder; the picked one's detail.
struct SavedQueriesView: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: DatabaseWorkspace
    @ObservedObject var model: DatabasesPageModel
    let shortcutsActive: Bool
    @EnvironmentObject private var store: DatabaseExplorerStore

    private var inbox: [InboxItem] {
        let all = store.inbox[root.id] ?? []
        let q = model.savedSearch.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { $0.title.lowercased().contains(q) || $0.sql.lowercased().contains(q) || $0.origin.name.lowercased().contains(q) }
    }

    private var queries: [SavedQuery] {
        let all = store.savedQueries[root.id] ?? []
        let q = model.savedSearch.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.name.lowercased().contains(q) || $0.sql.lowercased().contains(q) || ($0.folder ?? "").lowercased().contains(q)
                || ($0.description ?? "").lowercased().contains(q)
        }
    }

    /// Folders in order, top level ("") first.
    private var folders: [(name: String, queries: [SavedQuery])] {
        let grouped = Dictionary(grouping: queries) { $0.folder ?? "" }
        return grouped.keys.sorted { a, b in a.isEmpty != b.isEmpty ? a.isEmpty : a.localizedCaseInsensitiveCompare(b) == .orderedAscending }
            .map { ($0, grouped[$0]!.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) }
    }

    var body: some View {
        HStack(spacing: 0) {
            list
                .frame(width: 270)
                .background(AppShellTokens.sidebarBackground, in: Rectangle())
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: root.id) { store.reloadSavedQueries(projectID: root.id) }
    }

    // MARK: List

    private var list: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                SearchBar(placeholder: "Search name, SQL, folder", text: $model.savedSearch)
                IconButton(symbol: "arrow.clockwise", help: "Re-read .orchestrator/queries/") { store.reloadSavedQueries(projectID: root.id) }
                IconButton(symbol: "plus", help: "New query in a console (Save… keeps it)") {
                    workspace.openConsole(connectionID: workspace.selectedConnectionID)
                }
            }
            .padding(AppShellTokens.paddingM)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    sectionTitle("Inbox · from agents", count: inbox.count)
                    if inbox.isEmpty {
                        Text("Nothing waiting. Agents put SQL here with db_inbox_add; on Prod it's the only way their changes reach you.")
                            .scaledFont(.caption).foregroundStyle(AppShellTokens.tertiaryInk)
                            .padding(.horizontal, AppShellTokens.paddingL).padding(.bottom, AppShellTokens.paddingM)
                    }
                    ForEach(inbox) { inboxRow($0) }
                    ForEach(folders, id: \.name) { folder in
                        sectionTitle(folder.name.isEmpty ? "Queries" : folder.name, count: nil)
                        ForEach(folder.queries) { queryRow($0) }
                    }
                    if queries.isEmpty {
                        Text(model.savedSearch.isEmpty ? "No saved queries yet. Save one from a console (Save…)." : "No match.")
                            .scaledFont(.caption).foregroundStyle(AppShellTokens.tertiaryInk)
                            .padding(AppShellTokens.paddingL)
                    }
                }
                .padding(.bottom, AppShellTokens.paddingL)
            }
            Divider().opacity(0.4)
            Text("Saved queries live in .orchestrator/queries/*.sql and travel with the repo. Agents edit them with the db_saved_* tools; every change keeps a version you can restore.")
                .scaledFont(.system(size: 10.5))
                .foregroundStyle(AppShellTokens.tertiaryInk)
                .padding(AppShellTokens.paddingM)
        }
    }

    private func sectionTitle(_ title: String, count: Int?) -> some View {
        HStack {
            Text(title.uppercased()).scaledFont(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(AppShellTokens.secondaryInk)
            if let count { CountBadge(count: count, color: DatabasesStyle.staging) }
            Spacer()
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.top, AppShellTokens.paddingL)
        .padding(.bottom, 4)
    }

    private func paramBadge(_ sql: String) -> String {
        let p = SQLScript.parameters(sql)
        if p.isEmpty { return "sql" }
        return p.allSatisfy { Int($0) != nil } ? "$1" : ":p"
    }

    private func inboxRow(_ item: InboxItem) -> some View {
        let selected = workspace.selectedInboxItemID == item.id
        let env = item.connectionID.flatMap { store.connection($0) }?.environment
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(paramBadge(item.sql)).scaledFont(.system(size: 9.5, design: .monospaced)).foregroundStyle(AppShellTokens.secondaryInk).frame(width: 22)
                Text(item.title).scaledFont(.system(size: 12.5, weight: .medium)).lineLimit(1)
                Spacer(minLength: 4)
                if env == .prod { Chip(label: "prod", color: DatabasesStyle.prod, size: .compact) }
                Chip(label: item.isWrite ? "write" : "read", color: item.isWrite ? DatabasesStyle.prod : DatabasesStyle.local, size: .compact)
            }
            Text(InboxItemDetail.originLine(item)).scaledFont(.system(size: 10.5)).foregroundStyle(AppShellTokens.tertiaryInk).lineLimit(1)
                .padding(.leading, 28)
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium).fill(selected ? DatabasesStyle.selection : .clear))
        .contentShape(Rectangle())
        .onTapGesture {
            workspace.selectedInboxItemID = item.id
            workspace.selectedSavedQueryID = nil
        }
        .padding(.horizontal, AppShellTokens.paddingXS)
    }

    private func queryRow(_ q: SavedQuery) -> some View {
        let selected = workspace.selectedSavedQueryID == q.id && workspace.selectedInboxItemID == nil
        return HStack(spacing: 6) {
            Text(paramBadge(q.sql)).scaledFont(.system(size: 9.5, design: .monospaced)).foregroundStyle(AppShellTokens.secondaryInk).frame(width: 22)
            Text(q.name).scaledFont(.system(size: 12.5)).lineLimit(1)
            Spacer(minLength: 4)
            if case .agent = q.author { Chip(label: "agent", color: DatabasesStyle.keyword, size: .compact) }
            if !SQLScript.isReadOnly(q.sql) { Chip(label: "writes", color: DatabasesStyle.staging, size: .compact) }
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium).fill(selected ? DatabasesStyle.selection : .clear))
        .contentShape(Rectangle())
        .onTapGesture {
            workspace.selectedSavedQueryID = q.id
            workspace.selectedInboxItemID = nil
        }
        .contextMenu {
            Button("Open in Console") { openInConsole(q) }
            Button("Copy SQL") { DatabasesStyle.copy(q.sql) }
        }
        .padding(.horizontal, AppShellTokens.paddingXS)
    }

    private func openInConsole(_ q: SavedQuery) {
        workspace.openConsole(title: q.name, sql: q.sql, connectionID: (store.connections[root.id] ?? []).first { $0.name == q.connectionName }?.id,
                              savedQueryID: q.id)
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if let id = workspace.selectedInboxItemID, let item = store.inbox[root.id]?.first(where: { $0.id == id }) ?? model.inboxSeen[id] {
            InboxItemDetail(root: root, workspace: workspace, model: model, item: item, run: model.run("inbox:\(id.uuidString)"))
                .id(id)
        } else if let id = workspace.selectedSavedQueryID, let q = store.savedQueries[root.id]?.first(where: { $0.id == id }) {
            SavedQueryDetail(root: root, workspace: workspace, model: model, query: q, editor: model.editor(for: q),
                             run: model.run("saved:\(q.id)"), shortcutsActive: shortcutsActive)
                .id(q.id)
        } else {
            EmptyState(icon: "bookmark", iconSize: 34, title: "Saved queries",
                       message: "Pick a query or an Inbox item. Queries can take parameters (:name or $1) with presets of values.")
        }
    }
}
