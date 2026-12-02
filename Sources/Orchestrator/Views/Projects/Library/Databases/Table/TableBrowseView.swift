import SwiftUI
import OrchestratorCore
import OrchestratorDatabases
import OrchestratorUI

/// Screen 3: one table, browse only (changes are SQL you run in a
/// console). Header, WHERE + ORDER BY, a page of rows with previous /
/// next, Open as SQL in console, Export, and the selected row's record.
struct TableBrowseView: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: DatabaseWorkspace
    let model: DatabasesPageModel
    @ObservedObject var table: TableBrowseModel
    @EnvironmentObject private var store: DatabaseExplorerStore

    private var relation: RelationInfo? { store.schemas[table.connectionID]?.relation(schema: table.schema, name: table.name) }
    private var connection: DatabaseConnection? { store.connection(table.connectionID) }

    private struct LoadKey: Equatable {
        var query: TableBrowseModel.Query
        var hasRelation: Bool
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header
                filters
                rows
                footer
            }
            .frame(maxWidth: .infinity)
            if let relation, let result = table.result, let i = table.selectedRow, i < result.rows.count {
                Divider()
                RecordPanel(workspace: workspace, model: model, connectionID: table.connectionID, relation: relation,
                            columns: result.columns, row: result.rows[i], index: i + table.query.offset)
                    .frame(width: 340)
            }
        }
        .background(AppShellTokens.contentBackground, in: Rectangle())
        .task(id: LoadKey(query: table.query, hasRelation: relation != nil)) {
            if store.schemas[table.connectionID] == nil {
                if store.status[table.connectionID]?.isConnected != true { store.connect(table.connectionID) }
                return
            }
            guard let relation else { return }
            await table.load(relation, store: store)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: relation?.kind == .view || relation?.kind == .materializedView ? "eye" : "tablecells")
                .foregroundStyle(DatabasesStyle.primaryKey)
            Text("\(table.schema).\(table.name)").scaledFont(.system(size: 15, weight: .semibold)).textSelection(.enabled)
            if let relation {
                Text(stats(relation)).scaledFont(.callout).foregroundStyle(AppShellTokens.secondaryInk)
            }
            Spacer()
            Text("browse only · changes are SQL you run")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .padding(.horizontal, 9)
                .padding(.vertical, 2)
                .overlay(Capsule().stroke(DatabasesStyle.fieldStroke))
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.top, AppShellTokens.paddingL)
    }

    private func stats(_ r: RelationInfo) -> String {
        var parts: [String] = []
        if let n = r.estimatedRows, n >= 0 { parts.append("≈ \(n.formatted()) rows") }
        if let b = r.sizeBytes { parts.append(DatabasesStyle.bytes(b)) }
        parts.append("\(r.columns.count) columns")
        if !r.indexes.isEmpty { parts.append("\(r.indexes.count) indexes") }
        return parts.joined(separator: " · ")
    }

    private var filters: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            HStack(spacing: 8) {
                Text("WHERE").scaledFont(.system(size: 11.5, design: .monospaced)).foregroundStyle(DatabasesStyle.keyword)
                TextField("status = 'open'", text: $table.whereText)
                    .textFieldStyle(.plain)
                    .scaledFont(.system(size: 12, design: .monospaced))
                    .onSubmit { table.applyTyped() }
            }
            .databaseField()
            .frame(maxWidth: .infinity)
            HStack(spacing: 8) {
                Text("ORDER BY").scaledFont(.system(size: 11.5, design: .monospaced)).foregroundStyle(DatabasesStyle.keyword)
                TextField(relation?.columns.first(where: \.isPrimaryKey)?.name ?? "column", text: $table.orderText)
                    .textFieldStyle(.plain)
                    .scaledFont(.system(size: 12, design: .monospaced))
                    .onSubmit { table.applyTyped() }
            }
            .databaseField()
            .frame(maxWidth: 260)
            Button("Apply") { table.applyTyped() }.controlSize(.small)
        }
        .padding(AppShellTokens.paddingL)
    }

    @ViewBuilder
    private var rows: some View {
        Group {
            if let error = table.error {
                VStack(alignment: .leading, spacing: 6) {
                    Text("The server refused it").scaledFont(.headline)
                    Text(error).scaledFont(.system(size: 12, design: .monospaced)).foregroundStyle(DatabasesStyle.prod).textSelection(.enabled)
                }
                .padding(AppShellTokens.paddingL)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let result = table.result {
                ResultGrid(result: result, identity: "table:\(table.schema).\(table.name):\(table.loadNumber)",
                           tableName: relation?.qualifiedName,
                           onSelectRow: { table.selectedRow = $0 })
            } else if relation == nil, store.schemas[table.connectionID] != nil {
                EmptyState(icon: "questionmark.square.dashed", iconSize: 30, title: "Not in the schema",
                           message: "\(table.schema).\(table.name) isn't in the last introspection. Refresh the connection.")
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium))
        .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium).stroke(Color.primary.opacity(0.06)))
        .padding(.horizontal, AppShellTokens.paddingL)
        .frame(maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            if let result = table.result {
                let first = table.query.offset + (result.rows.isEmpty ? 0 : 1)
                Text("Rows \(first)–\(table.query.offset + result.rows.count)")
            }
            if let d = table.duration { Text(DatabasesStyle.duration(d)) }
            if table.loading { ProgressView().controlSize(.mini) }
            Button { table.page(-1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.borderless)
                .disabled(table.query.offset == 0 || table.loading)
                .help("Previous \(TableBrowseModel.pageSize)")
            Button { table.page(1) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.borderless)
                .disabled(!table.hasNextPage || table.loading)
                .help("Next \(TableBrowseModel.pageSize)")
            Spacer()
            if let relation {
                Button("Open as SQL in Console") {
                    workspace.openConsole(title: table.name, sql: table.consoleSQL(relation), connectionID: table.connectionID)
                }
                .buttonStyle(.borderless)
            }
            ExportMenu(result: table.result, baseName: table.name)
        }
        .scaledFont(.system(size: 12))
        .foregroundStyle(AppShellTokens.secondaryInk)
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
    }
}
