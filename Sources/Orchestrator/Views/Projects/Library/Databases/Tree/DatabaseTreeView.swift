import SwiftUI
import OrchestratorCore
import OrchestratorDatabases
import OrchestratorUI

/// Screen 1's left column: the project's connections → schemas → tables,
/// views, materialized views, functions, sequences, types → a table's
/// columns and indexes. One flat `LazyVStack` of `DatabaseTree.rows`.
struct DatabaseTreeView: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: DatabaseWorkspace
    @ObservedObject var model: DatabasesPageModel
    @EnvironmentObject private var store: DatabaseExplorerStore

    private var rows: [DatabaseTreeRow] {
        DatabaseTree.rows(connections: store.connections[root.id] ?? [], status: store.status, schemas: store.schemas,
                          schemaErrors: store.schemaErrors, expanded: workspace.expanded, filter: model.treeFilter)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                SearchBar(placeholder: "Filter objects", text: $model.treeFilter)
                IconButton(symbol: "plus", help: "New connection") { model.connectionSheet = .new(projectID: root.id) }
                IconButton(symbol: "arrow.clockwise", help: "Refresh the schema of the selected connection") {
                    guard let id = workspace.selectedConnectionID else { return }
                    Task { await store.refreshSchema(id) }
                }
            }
            .padding(AppShellTokens.paddingM)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text("CONNECTIONS")
                        .scaledFont(.system(size: 10, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .padding(.horizontal, AppShellTokens.paddingL)
                        .padding(.vertical, 4)
                    ForEach(rows) { row in
                        DatabaseTreeRowView(row: row, root: root, workspace: workspace, model: model)
                    }
                }
                .padding(.bottom, AppShellTokens.paddingL)
            }
        }
        .background(AppShellTokens.sidebarBackground, in: Rectangle())
    }
}

/// One row of the tree, with its taps and right-click menu.
struct DatabaseTreeRowView: View {
    let row: DatabaseTreeRow
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: DatabaseWorkspace
    let model: DatabasesPageModel
    @EnvironmentObject private var store: DatabaseExplorerStore

    var body: some View {
        HStack(spacing: 5) {
            if row.isExpandable {
                Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
                    .scaledFont(.system(size: 8, weight: .bold))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                    .frame(width: 10)
            } else {
                Color.clear.frame(width: 10)
            }
            label
        }
        .padding(.leading, CGFloat(row.depth) * 12 + AppShellTokens.paddingM)
        .padding(.trailing, AppShellTokens.paddingM)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isSelected ? DatabasesStyle.selection : .clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { doubleTap() }
        .onTapGesture { tap() }
        .contextMenu { menu }
    }

    private var isSelected: Bool {
        switch row.kind {
        case .connection(let c):
            return workspace.selectedConnectionID == c.id && workspace.page == .console
        case .relation(let cid, let rel):
            return workspace.page == .table(connectionID: cid, schema: rel.schema, name: rel.name)
        default:
            return false
        }
    }

    // MARK: Label

    @ViewBuilder
    private var label: some View {
        switch row.kind {
        case .connection(let c):
            Circle().fill(DatabasesStyle.color(store.status[c.id])).frame(width: 7, height: 7)
                .help(statusHelp(c))
            Text(c.name).scaledFont(.system(size: 12.5, weight: .semibold)).lineLimit(1)
            if let origin = c.awaitingAuthentication {
                Image(systemName: "key.fill").scaledFont(.system(size: 9)).foregroundStyle(.orange)
                    .help("Added by \(origin.name): set up its authentication (click)")
            }
            Text(connectionDetail(c)).scaledFont(.system(size: 10.5)).foregroundStyle(AppShellTokens.tertiaryInk).lineLimit(1)
            Spacer(minLength: 2)
            Text(c.environment.title.lowercased())
                .scaledFont(.system(size: 9, weight: .semibold))
                .foregroundStyle(DatabasesStyle.color(c.environment))
        case .schema(_, let name):
            Image(systemName: "square.stack.3d.up").scaledFont(.system(size: 10)).foregroundStyle(DatabasesStyle.keyword)
            Text(name).scaledFont(.system(size: 12.5)).lineLimit(1)
        case .group(_, _, let group, let count):
            Text(group.title).scaledFont(.system(size: 12)).foregroundStyle(AppShellTokens.secondaryInk)
            Text("\(count)").scaledFont(.system(size: 10.5)).foregroundStyle(AppShellTokens.tertiaryInk)
        case .relation(_, let rel):
            Image(systemName: icon(rel.kind)).scaledFont(.system(size: 10)).foregroundStyle(DatabasesStyle.primaryKey)
            Text(rel.name).scaledFont(.system(size: 12.5)).lineLimit(1)
            Spacer(minLength: 2)
            if let n = rel.estimatedRows, n >= 0 {
                Text(DatabaseTree.shortCount(n)).scaledFont(.system(size: 10.5).monospacedDigit()).foregroundStyle(AppShellTokens.tertiaryInk)
            }
        case .column(let col):
            Text(col.name).scaledFont(.system(size: 12, design: .monospaced)).lineLimit(1)
            if col.isPrimaryKey { Image(systemName: "key.fill").scaledFont(.system(size: 8)).foregroundStyle(DatabasesStyle.primaryKey).help("Primary key") }
            if let ref = col.references {
                Image(systemName: "arrow.up.right").scaledFont(.system(size: 8, weight: .bold)).foregroundStyle(DatabasesStyle.link).help("→ \(ref)")
            }
            Spacer(minLength: 2)
            Text(col.type + (col.nullable ? "" : " not null"))
                .scaledFont(.system(size: 10.5))
                .foregroundStyle(AppShellTokens.tertiaryInk)
                .lineLimit(1)
        case .indexes(_, let rel):
            Text("\(rel.indexes.count) index\(rel.indexes.count == 1 ? "" : "es"): " + rel.indexes.map(\.name).joined(separator: ", "))
                .scaledFont(.system(size: 10.5))
                .foregroundStyle(AppShellTokens.tertiaryInk)
                .lineLimit(1)
                .help(rel.indexes.map(\.definition).joined(separator: "\n"))
        case .function(let f):
            Image(systemName: "function").scaledFont(.system(size: 10)).foregroundStyle(DatabasesStyle.link)
            Text("\(f.name)(\(f.arguments))").scaledFont(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 2)
            Text(f.returns).scaledFont(.system(size: 10.5)).foregroundStyle(AppShellTokens.tertiaryInk).lineLimit(1)
        case .sequence(let s):
            Image(systemName: "number").scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.secondaryInk)
            Text(s).scaledFont(.system(size: 12)).lineLimit(1)
        case .type(let t):
            Image(systemName: "t.square").scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.secondaryInk)
            Text(t.name).scaledFont(.system(size: 12)).lineLimit(1)
            Text(t.kind == "enum" ? t.enumLabels.joined(separator: ", ") : t.kind)
                .scaledFont(.system(size: 10.5)).foregroundStyle(AppShellTokens.tertiaryInk).lineLimit(1)
        case .note(let text, let isError):
            Text(text).scaledFont(.system(size: 11)).foregroundStyle(isError ? DatabasesStyle.prod : Color.secondary).lineLimit(3)
        }
    }

    private func icon(_ kind: RelationKind) -> String {
        switch kind {
        case .table, .partitionedTable: return "tablecells"
        case .foreignTable: return "tablecells.badge.ellipsis"
        case .view: return "eye"
        case .materializedView: return "eye.square"
        }
    }

    private func connectionDetail(_ c: DatabaseConnection) -> String {
        if c.awaitingAuthentication != nil { return "needs authentication" }
        switch store.status[c.id] {
        case .connected(let v): return "\(c.host):\(c.port) · PG \(v)"
        case .connecting: return "connecting…"
        case .failed: return "failed"
        default: return c.sshTunnel != nil ? "ssh · \(c.writesLabel)" : c.writesLabel
        }
    }

    private func statusHelp(_ c: DatabaseConnection) -> String {
        switch store.status[c.id] {
        case .connected(let v): return "Connected · PostgreSQL \(v)"
        case .connecting: return "Connecting…"
        case .failed(let message): return "Failed: \(message)"
        default: return "Disconnected · double-click to connect"
        }
    }

    // MARK: Actions

    private func tap() {
        switch row.kind {
        case .connection(let c) where c.awaitingAuthentication != nil:
            workspace.selectedConnectionID = c.id
            model.connectionSheet = ConnectionDraft(c)
        case .connection(let c):
            workspace.selectedConnectionID = c.id
            let opening = !row.isExpanded
            workspace.toggleExpanded(row.id)
            if opening, !(store.status[c.id]?.isConnected ?? false) || store.schemas[c.id] == nil {
                store.connect(c.id)
            }
        case .relation(let cid, let rel):
            model.openTable(workspace, connectionID: cid, schema: rel.schema, name: rel.name)
        case .schema, .group:
            workspace.toggleExpanded(row.id)
        default:
            break
        }
    }

    private func doubleTap() {
        switch row.kind {
        case .connection(let c) where c.awaitingAuthentication != nil:
            tap()
        case .connection(let c):
            workspace.selectedConnectionID = c.id
            workspace.expanded.insert(row.id)
            store.connect(c.id)
        case .relation(let cid, let rel):
            workspace.openConsole(title: rel.name, sql: "SELECT * FROM \(rel.qualifiedName) LIMIT 100;", connectionID: cid)
        case .function(let f):
            DatabasesStyle.copy("\(SQLIdentifier.quote(f.schema)).\(SQLIdentifier.quote(f.name))")
        default:
            tap()
        }
    }

    @ViewBuilder
    private var menu: some View {
        switch row.kind {
        case .connection(let c):
            if c.awaitingAuthentication != nil {
                Button("Set Up Authentication…") { model.connectionSheet = ConnectionDraft(c) }
            } else if store.status[c.id]?.isConnected == true {
                Button("Disconnect") { store.disconnect(c.id) }
            } else {
                Button("Connect") {
                    workspace.expanded.insert(row.id)
                    store.connect(c.id)
                }
            }
            Button("New Console") { workspace.openConsole(connectionID: c.id) }
            Button("Refresh Schema") { Task { await store.refreshSchema(c.id) } }
            Divider()
            Button("Edit…") { model.connectionSheet = ConnectionDraft(c) }
            Button("Copy URL") { DatabasesStyle.copy(c.displayURL) }
            Divider()
            Button("Delete…", role: .destructive) { model.pendingDelete = c }
        case .relation(let cid, let rel):
            Button("Browse") { model.openTable(workspace, connectionID: cid, schema: rel.schema, name: rel.name) }
            Button("SELECT … LIMIT 100 in a Console") {
                workspace.openConsole(title: rel.name, sql: "SELECT * FROM \(rel.qualifiedName) LIMIT 100;", connectionID: cid)
            }
            Button("Copy Name") { DatabasesStyle.copy(rel.qualifiedName) }
            if !rel.columns.isEmpty {
                Button("Copy Column List") { DatabasesStyle.copy(rel.columns.map { SQLIdentifier.quote($0.name) }.joined(separator: ", ")) }
            }
        case .column(let col):
            Button("Copy Name") { DatabasesStyle.copy(SQLIdentifier.quote(col.name)) }
            Button("Copy Type") { DatabasesStyle.copy(col.type) }
        case .indexes(_, let rel):
            Button("Copy Definitions") { DatabasesStyle.copy(rel.indexes.map(\.definition).joined(separator: ";\n") + ";") }
        case .function(let f):
            Button("Copy Name") { DatabasesStyle.copy("\(SQLIdentifier.quote(f.schema)).\(SQLIdentifier.quote(f.name))") }
        case .sequence(let s):
            Button("Copy Name") { DatabasesStyle.copy(s) }
        case .type(let t):
            Button("Copy Name") { DatabasesStyle.copy("\(SQLIdentifier.quote(t.schema)).\(SQLIdentifier.quote(t.name))") }
        case .schema(let cid, let name):
            Button("New Console Here") {
                workspace.openConsole(sql: "SET search_path TO \(SQLIdentifier.quote(name)), public;\n\n", connectionID: cid)
            }
            Button("Copy Name") { DatabasesStyle.copy(name) }
        default:
            EmptyView()
        }
    }
}
