import SwiftUI
import OrchestratorDatabases
import OrchestratorUI

/// The selected row of a table page: each column's value (jsonb pretty
/// printed), foreign keys as links to the referenced row, and "Referenced
/// by" (foreign keys elsewhere that point at this table), each opening that
/// table filtered by this row's value.
struct RecordPanel: View {
    @ObservedObject var workspace: DatabaseWorkspace
    let model: DatabasesPageModel
    let connectionID: UUID
    let relation: RelationInfo
    let columns: [ResultColumn]
    let row: [String?]
    let index: Int
    @EnvironmentObject private var store: DatabaseExplorerStore

    private func value(_ name: String) -> String?? {
        guard let i = columns.firstIndex(where: { $0.name == name }), i < row.count else { return .none }
        return .some(row[i])
    }

    /// The single-column foreign key of a column, if any.
    private func foreignKey(_ column: String) -> ForeignKeyInfo? {
        relation.foreignKeys.first { $0.columns == [column] && $0.referencedColumns.count == 1 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Row \(index + 1)").scaledFont(.system(size: 13, weight: .semibold))
                if let pk = relation.columns.first(where: \.isPrimaryKey), let v = value(pk.name) {
                    Text(v ?? "NULL").scaledFont(.system(size: 11, design: .monospaced)).foregroundStyle(AppShellTokens.secondaryInk).lineLimit(1)
                }
                Spacer()
                Menu {
                    ForEach([ResultFormat.json, .insert, .tsv], id: \.self) { f in
                        Button(f.title) { DatabasesStyle.copy(f.render(columns: columns, rows: [row], table: relation.qualifiedName)) }
                    }
                } label: {
                    Text("Copy as ▾").scaledFont(.system(size: 12))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                IconButton(symbol: "xmark", help: "Close") { model.table(connectionID, relation.schema, relation.name).selectedRow = nil }
            }
            .padding(AppShellTokens.paddingL)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { i, col in
                        field(col, i < row.count ? row[i] : nil)
                    }
                    referencedBy
                }
                .padding(AppShellTokens.paddingL)
            }
        }
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    @ViewBuilder
    private func field(_ col: ResultColumn, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(col.name).scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                Text(col.typeLabel).scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.tertiaryInk)
            }
            if let fk = foreignKey(col.name), let value {
                Button {
                    model.openTable(workspace, connectionID: connectionID, schema: fk.referencedSchema, name: fk.referencedTable,
                                    where: TableBrowseQuery.equals(fk.referencedColumns[0], value))
                } label: {
                    HStack(spacing: 4) {
                        Text(value).scaledFont(.system(size: 12, design: .monospaced))
                        Text("↗ \(fk.referencedTable)").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                    }
                    .foregroundStyle(DatabasesStyle.link)
                }
                .buttonStyle(.plain)
                .help("Open \(fk.referencedSchema).\(fk.referencedTable) where \(fk.referencedColumns[0]) = this value")
            } else if let value {
                if col.isJSON, let pretty = ResultFormat.prettyJSON(value) {
                    Text(pretty)
                        .scaledFont(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(AppShellTokens.paddingM)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium).fill(DatabasesStyle.field))
                } else {
                    Text(value.count > 4000 ? String(value.prefix(4000)) + "…" : value)
                        .scaledFont(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                }
            } else {
                Text("NULL").scaledFont(AppFont.system(size: 12, design: .monospaced).italic()).foregroundStyle(AppShellTokens.secondaryInk)
            }
        }
        .contextMenu {
            Button("Copy Value") { DatabasesStyle.copy(value ?? "NULL") }
            Button("Copy Column Name") { DatabasesStyle.copy(col.name) }
        }
    }

    @ViewBuilder
    private var referencedBy: some View {
        let refs = store.schemas[connectionID]?.references(to: relation.schema, relation.name) ?? []
        if !refs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Divider().opacity(0.4)
                Text("Referenced by").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                ForEach(Array(refs.enumerated()), id: \.offset) { _, ref in
                    let fk = ref.foreignKey
                    let target = fk.referencedColumns.first.flatMap { value($0) }
                    Button {
                        guard let column = fk.columns.first, let target else { return }
                        model.openTable(workspace, connectionID: connectionID, schema: ref.relation.schema, name: ref.relation.name,
                                        where: TableBrowseQuery.equals(column, target))
                    } label: {
                        Text("\(ref.relation.name).\(fk.columns.joined(separator: ", ")) ↗")
                            .scaledFont(.system(size: 12))
                            .foregroundStyle(DatabasesStyle.link)
                    }
                    .buttonStyle(.plain)
                    .disabled(target == nil || fk.columns.count != 1)
                }
            }
        }
    }
}
