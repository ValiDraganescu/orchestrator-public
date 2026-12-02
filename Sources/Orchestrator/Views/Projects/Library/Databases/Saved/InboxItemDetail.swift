import SwiftUI
import OrchestratorCore
import OrchestratorDatabases
import OrchestratorUI

/// An Inbox item: SQL an agent wrote for you to run by hand. The agent's
/// note, the SQL, and Run (with the write guard; once it ran, the item is
/// marked ran), Keep as saved query, Open in console, Discard.
struct InboxItemDetail: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: DatabaseWorkspace
    let model: DatabasesPageModel
    let item: InboxItem
    @ObservedObject var run: ConsoleRunModel
    @EnvironmentObject private var store: DatabaseExplorerStore
    @State private var connectionID: UUID?
    @State private var values: [String: String?] = [:]
    @State private var error: String?

    static func originLine(_ item: InboxItem) -> String {
        var from = "from chat \u{201C}\(item.origin.name)\u{201D}"
        if let p = item.origin.projectName { from += " in \(p)" }
        return from + " · " + DatabasesStyle.relative(item.createdAt)
    }

    private var isOpen: Bool { store.inbox[root.id]?.contains { $0.id == item.id } ?? false }
    private var connection: DatabaseConnection? { (connectionID ?? item.connectionID).flatMap { store.connection($0) } }
    private var names: [String] { SQLScript.parameters(item.sql) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
                HStack(spacing: AppShellTokens.paddingM) {
                    Text(item.title).scaledFont(.system(size: 15, weight: .semibold))
                    Chip(label: item.isWrite ? "write" : "read", color: item.isWrite ? DatabasesStyle.prod : DatabasesStyle.local, size: .compact)
                    if connection?.environment == .prod { Chip(label: "prod", color: DatabasesStyle.prod, style: .solid, size: .compact) }
                    Spacer()
                    Text(Self.originLine(item)).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                }
                if !isOpen {
                    Text("No longer in the Inbox (ran, kept or discarded).").scaledFont(.caption).foregroundStyle(DatabasesStyle.staging)
                }
                if let note = item.note, !note.isEmpty {
                    Text(note)
                        .scaledFont(.callout)
                        .textSelection(.enabled)
                        .padding(AppShellTokens.paddingM)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(DatabasesStyle.field))
                }
                ReadOnlyCodeView(text: item.sql)
                    .frame(height: min(260, max(80, CGFloat(item.sql.split(separator: "\n").count) * 19 + 24)))
                    .clipShape(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1))
                if !names.isEmpty {
                    ParameterFields(names: names, types: types, values: $values, schema: connection.flatMap { store.schemas[$0.id] })
                }
                actions
                if let error { Text(error).scaledFont(.caption).foregroundStyle(DatabasesStyle.prod) }
            }
            .padding(AppShellTokens.paddingL)
            .background(AppShellTokens.panelBackground, in: Rectangle())
            Divider().opacity(0.4)
            ResultsPane(run: run, connection: connection, key: "inbox:\(item.id)")
        }
        .background(AppShellTokens.contentBackground, in: Rectangle())
        .onAppear { model.inboxSeen[item.id] = item }
    }

    private var types: [String: String] {
        var t: [String: String] = [:]
        for p in item.parameters { if let type = p.type { t[p.name] = type } }
        return t
    }

    private var actions: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Picker("On", selection: Binding(get: { connectionID ?? item.connectionID }, set: { connectionID = $0 })) {
                Text("Pick a connection").tag(UUID?.none)
                ForEach(store.connections[root.id] ?? []) { c in Text("\(c.name) · \(c.database)").tag(UUID?.some(c.id)) }
            }
            .frame(maxWidth: 240)
            Button {
                guard let connection else { return }
                let id = item.id
                run.start(item.sql, parameters: values, connection: connection, store: store) {
                    store.setInboxStatus(id, .ran)
                }
            } label: {
                Label(run.isRunning ? "Running…" : "Run", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(connection == nil || run.isRunning)
            Button("Keep as Saved Query") {
                do {
                    let saved = try store.keepInboxItem(item.id, folder: nil)
                    workspace.selectedInboxItemID = nil
                    workspace.selectedSavedQueryID = saved.id
                } catch {
                    self.error = error.localizedDescription
                }
            }
            .disabled(!isOpen)
            Button("Open in Console") {
                workspace.openConsole(title: item.title, sql: item.sql, connectionID: connection?.id, parameterValues: values)
            }
            Spacer()
            Button("Discard", role: .destructive) {
                store.setInboxStatus(item.id, .discarded)
                workspace.selectedInboxItemID = nil
            }
            .disabled(!isOpen)
        }
        .controlSize(.small)
    }
}
