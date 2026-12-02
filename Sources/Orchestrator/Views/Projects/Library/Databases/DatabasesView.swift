import SwiftUI
import OrchestratorCore
import OrchestratorDatabases
import OrchestratorUI

/// Project ▸ Library ▸ Databases: the connections tree on the left, the
/// page `DatabaseWorkspace.page` names (console, table, saved queries,
/// findings) with the strip over it, and the DB agent's panel on the right
/// when open (`DBAgentPanel`). Everything is the
/// project's own: its workspace (`store.workspace(for:)`) and page model
/// (`DatabasesPageModel.of`). The connection sheet, the delete confirmation
/// and the write approval sheet are hoisted here. See `CLAUDE.md` beside.
struct DatabasesView: View {
    @ObservedObject var root: RootProject
    @EnvironmentObject private var databases: DatabaseExplorerStore
    @EnvironmentObject private var state: AppState
    @Environment(\.screenIsShown) private var shown

    var body: some View {
        DatabasesPage(root: root, workspace: databases.workspace(for: root.id), model: .of(root.id), store: databases,
                      shortcutsActive: shown && state.currentTab == .projects, isVisible: shown && state.currentTab == .projects)
            .task(id: root.id) { databases.load(projectID: root.id) }
    }
}

private struct DatabasesPage: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: DatabaseWorkspace
    @ObservedObject var model: DatabasesPageModel
    @ObservedObject var store: DatabaseExplorerStore
    let shortcutsActive: Bool
    /// Whether the page is on screen (the DB agent's terminal hides with it).
    let isVisible: Bool
    @State private var width: CGFloat = 0

    private var connections: [DatabaseConnection]? { store.connections[root.id] }

    private var approval: Binding<WriteApproval?> {
        Binding(get: { store.approvalRuns[root.id]?.first?.approval ?? store.pendingApprovals[root.id]?.first }, set: { _ in })
    }

    var body: some View {
        withAgentPanel
            .sheet(item: $model.connectionSheet) { draft in
                ConnectionSheet(root: root, workspace: workspace, draft: draft) { model.connectionSheet = nil }
                    .environmentObject(store)
            }
            .confirmationDialog(model.pendingDelete.map { "Delete \($0.name)?" } ?? "", isPresented: Binding(
                get: { model.pendingDelete != nil }, set: { if !$0 { model.pendingDelete = nil } }
            ), presenting: model.pendingDelete) { c in
                Button("Delete", role: .destructive) {
                    store.delete(c.id)
                    if workspace.selectedConnectionID == c.id { workspace.selectedConnectionID = connections?.first?.id }
                    if case .table(let id, _, _) = workspace.page, id == c.id { workspace.page = .console }
                }
            } message: { c in
                Text("\(c.displayURL) leaves this project, with its saved password. Saved queries, findings and history stay.")
            }
            .overlay(alignment: .bottom) {
                if let toast = model.toast {
                    ActionToast(text: toast, icon: "doc.on.doc")
                        .padding(.bottom, AppShellTokens.paddingXL)
                        .transition(.opacity)
                }
            }
            .onChange(of: model.toast) { _, value in
                guard value != nil else { return }
                ActionToast.scheduleDismiss(after: 2.5, current: $model.toast)
            }
            .background {
                // Hoisted apart from the connection sheet: one sheet per view.
                Color.clear.sheet(item: approval) { a in
                    ApprovalSheet(approval: a) { sql, connectionID in
                        workspace.openConsole(title: "write", sql: sql, connectionID: connectionID)
                    }
                    .environmentObject(store)
                }
            }
            .task(id: connections?.count) {
                // The picked connection defaults to the first one.
                if let list = connections, !list.isEmpty,
                   workspace.selectedConnectionID == nil || !list.contains(where: { $0.id == workspace.selectedConnectionID }) {
                    workspace.selectedConnectionID = list.first?.id
                }
                if connections?.isEmpty == true { await detectDotEnv() }
            }
    }

    /// The page, and the DB agent beside it while its panel is open.
    private var withAgentPanel: some View {
        HStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if workspace.agentPanelOpen {
                DBAgentPanel(root: root, workspace: workspace, isVisible: isVisible, totalWidth: width)
                    .transition(.move(edge: .trailing))
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(.smooth(duration: 0.2), value: workspace.agentPanelOpen)
    }

    @ViewBuilder
    private var content: some View {
        if let connections, connections.isEmpty {
            DatabasesEmptyView(root: root, model: model)
        } else if connections == nil {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 0) {
                // The tree on the window's ground, the strip's glass over the
                // page, the page on a content sheet.
                DatabaseTreeView(root: root, workspace: workspace, model: model)
                    .frame(width: 250)
                VStack(spacing: 0) {
                    DatabasesTopStrip(root: root, workspace: workspace, model: model)
                    page
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentSheet()
                        .padding([.trailing, .bottom], AppShellTokens.paddingM)
                }
            }
        }
    }

    @ViewBuilder
    private var page: some View {
        switch workspace.page {
        case .console:
            ConsoleView(root: root, workspace: workspace, model: model, shortcutsActive: shortcutsActive)
        case .table(let connectionID, let schema, let name):
            TableBrowseView(root: root, workspace: workspace, model: model, table: model.table(connectionID, schema, name))
                .id("\(connectionID):\(schema).\(name)")
        case .savedQueries:
            SavedQueriesView(root: root, workspace: workspace, model: model, shortcutsActive: shortcutsActive)
        case .findings:
            FindingsView(root: root, workspace: workspace, model: model)
        }
    }

    /// A postgres URL in the project root's `.env.local` / `.env`, read off
    /// the main actor.
    private func detectDotEnv() async {
        let dir = root.cwd
        let found = await Task.detached { () -> DatabasesPageModel.DetectedURL? in
            for file in [".env.local", ".env", ".env.development"] {
                let path = (dir as NSString).appendingPathComponent(file)
                guard let text = try? String(contentsOfFile: path, encoding: .utf8),
                      let hit = PostgresURL.detect(inDotEnv: text) else { continue }
                return DatabasesPageModel.DetectedURL(file: file, variable: hit.variable, url: hit.url)
            }
            return nil
        }.value
        if model.detected != found { model.detected = found }
    }
}

/// No connections yet: a card with New connection and, when the project's
/// `.env` has a postgres URL, the detected one ready to prefill the sheet.
private struct DatabasesEmptyView: View {
    @ObservedObject var root: RootProject
    @ObservedObject var model: DatabasesPageModel

    var body: some View {
        VStack {
            Spacer()
            Card {
                VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
                    HStack(spacing: 10) {
                        Image(systemName: "cylinder.split.1x2").scaledFont(.system(size: 26)).foregroundStyle(DatabasesStyle.link)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Databases of \(root.displayTitle)").scaledFont(.title3.weight(.semibold))
                            Text("Connections belong to this project. Writes always ask; on Prod, agents only read.")
                                .scaledFont(.callout).foregroundStyle(AppShellTokens.secondaryInk)
                        }
                    }
                    if let d = model.detected, let parsed = PostgresURL.parse(d.url) {
                        HStack(spacing: 10) {
                            Image(systemName: "sparkle.magnifyingglass").foregroundStyle(DatabasesStyle.local)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Detected \(d.variable) in \(d.file)").scaledFont(.system(size: 12.5, weight: .medium))
                                Text("postgres://\(parsed.user)@\(parsed.host):\(parsed.port)/\(parsed.database)")
                                    .scaledFont(.system(size: 11.5, design: .monospaced)).foregroundStyle(AppShellTokens.secondaryInk)
                            }
                            Spacer()
                            Button("Use It…") {
                                var draft = ConnectionDraft.new(projectID: root.id)
                                draft.url = d.url
                                draft.apply(url: d.url)
                                draft.detectedFrom = "\(d.file) · \(d.variable)"
                                model.connectionSheet = draft
                            }
                        }
                        .padding(AppShellTokens.paddingM)
                        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(DatabasesStyle.local.opacity(0.1)))
                    }
                    HStack {
                        Spacer()
                        Button("New Connection…") { model.connectionSheet = .new(projectID: root.id) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(AppShellTokens.paddingXL)
            }
            .frame(maxWidth: 560)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(AppShellTokens.paddingXXL)
    }
}
