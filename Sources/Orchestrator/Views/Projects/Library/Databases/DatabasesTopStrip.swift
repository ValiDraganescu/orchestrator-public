import SwiftUI
import OrchestratorCore
import OrchestratorDatabases
import OrchestratorUI

/// The strip over the Databases pane: the selected connection (env dot,
/// name · database, writes ask / read-only), the pages (Console, Saved
/// queries with the open Inbox count, Findings with the open count), and
/// the DB agent.
struct DatabasesTopStrip: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: DatabaseWorkspace
    let model: DatabasesPageModel
    @EnvironmentObject private var store: DatabaseExplorerStore

    private var connection: DatabaseConnection? { workspace.selectedConnectionID.flatMap { store.connection($0) } }
    private var inboxCount: Int { store.inbox[root.id]?.count ?? 0 }
    private var openFindings: Int { store.findings[root.id]?.filter { $0.status == .open }.count ?? 0 }

    var body: some View {
        // Liquid Glass on the window's ground: the connection menu and the
        // DB agent are glass buttons, the pages one glass capsule with the
        // current page lifted; neighbours share one container.
        GlassBarRow(spacing: AppShellTokens.paddingM) {
            if let c = connection {
                Menu {
                    ForEach(store.connections[root.id] ?? []) { other in
                        Button("\(other.name) · \(other.database)") { workspace.selectedConnectionID = other.id }
                    }
                    Divider()
                    Button("Edit \(c.name)…") { model.connectionSheet = ConnectionDraft(c) }
                    Button("New Connection…") { model.connectionSheet = .new(projectID: root.id) }
                } label: {
                    HStack(spacing: 6) {
                        EnvDot(environment: c.environment)
                        Text("\(c.name) · \(c.database)").scaledFont(.system(size: 12, weight: .medium))
                        Text(c.writesLabel).scaledFont(.system(size: 10.5)).foregroundStyle(AppShellTokens.secondaryInk)
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.glass)
                .fixedSize()
            }
            HStack(spacing: 2) {
            pageButton("Console", "terminal", selected: isConsole) { workspace.page = .console }
            if case .table(_, let schema, let name) = workspace.page {
                pageButton("\(schema).\(name)", "tablecells", selected: true) {}
            }
            pageButton("Saved queries", "bookmark", selected: workspace.page == .savedQueries, badge: inboxCount, badgeColor: DatabasesStyle.staging) {
                workspace.page = .savedQueries
                if workspace.selectedInboxItemID == nil, workspace.selectedSavedQueryID == nil, let first = store.inbox[root.id]?.first {
                    workspace.selectedInboxItemID = first.id
                }
            }
            pageButton("Findings", "stethoscope", selected: workspace.page == .findings, badge: openFindings, badgeColor: DatabasesStyle.prod) {
                workspace.page = .findings
            }
            }
            .padding(3)
            .glassCapsule()
            .fixedSize()
            Spacer(minLength: 0)
            if let pending = store.pendingApprovals[root.id], !pending.isEmpty {
                Chip(label: "\(pending.count) waiting", color: DatabasesStyle.staging, style: .solid, size: .regular)
            }
            if let open = store.openDBAgent {
                Button {
                    if workspace.agentPanelOpen { workspace.agentPanelOpen = false } else { open(root.id) }
                } label: {
                    Label("DB agent", systemImage: workspace.agentPanelOpen ? "sidebar.right" : "sparkles")
                }
                .tint(workspace.agentPanelOpen ? DatabasesStyle.accent : nil)
                .buttonStyle(.glass)
                .help(workspace.agentPanelOpen ? "Hide the DB agent's panel (it keeps running)"
                      : "Open the project's DB agent (orc-db) beside the page: plans, schema diffs, ER diagrams, seed data, fixes into your Inbox")
            }
        }
        .padding(.horizontal, AppShellTokens.paddingS)
        .padding(.vertical, AppShellTokens.paddingS)
    }

    private var isConsole: Bool { workspace.page == .console }

    private func pageButton(_ title: String, _ icon: String, selected: Bool, badge: Int = 0, badgeColor: Color = DatabasesStyle.accent,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).scaledFont(.system(size: 11))
                Text(title).scaledFont(.system(size: 12, weight: selected ? .semibold : .regular)).lineLimit(1)
                CountBadge(count: badge, color: badgeColor)
            }
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .segmentHighlight(isSelected: selected)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
