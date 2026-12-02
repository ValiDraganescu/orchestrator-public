import SwiftUI
import OrchestratorCore
import OrchestratorDatabases
import OrchestratorSyntax
import OrchestratorUI

/// One saved query: header (name, folder, description, author and the
/// agent's last change with its versions), the editable SQL, the
/// parameters panel (types, values, presets), Run with the write guard,
/// Open in console, and its results.
struct SavedQueryDetail: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: DatabaseWorkspace
    let model: DatabasesPageModel
    let query: SavedQuery
    @ObservedObject var editor: SavedQueryEditor
    @ObservedObject var run: ConsoleRunModel
    let shortcutsActive: Bool
    @EnvironmentObject private var store: DatabaseExplorerStore
    @State private var showVersions = false
    @State private var newPreset = ""
    @State private var addingPreset = false
    @State private var confirmDelete = false

    private var connections: [DatabaseConnection] { store.connections[root.id] ?? [] }
    private var connection: DatabaseConnection? { editor.connectionID.flatMap { store.connection($0) } }
    private var parameterNames: [String] { SQLScript.parameters(editor.sql) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.4)
            HStack(spacing: 0) {
                VSplitView {
                    CodeEditor(text: $editor.sql, language: .sql, documentVersion: editor.documentVersion, fontSize: 13)
                        .frame(minHeight: 100, idealHeight: 240)
                    ResultsPane(run: run, connection: connection, key: "saved:\(query.id)")
                        .frame(minHeight: 140)
                }
                Divider()
                parametersPanel
                    .frame(width: 280)
            }
        }
        .background(AppShellTokens.contentBackground, in: Rectangle())
        .task(id: query.id) { editor.load(store: store, projectID: root.id) }
        .onChange(of: query) { _, q in editor.sync(q) }
        .task(id: DescribeKey(sql: editor.sql, connectionID: editor.connectionID,
                              connected: editor.connectionID.map { store.status[$0]?.isConnected == true } ?? false)) {
            await describe()
        }
        .confirmationDialog("Delete \(query.name)?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                try? store.deleteQuery(query.id, projectID: root.id, author: .user)
                model.dropEditor(query.id)
                workspace.selectedSavedQueryID = nil
            }
        } message: {
            Text("The file goes; its text is kept as a version you can bring back.")
        }
    }

    private struct DescribeKey: Equatable {
        var sql: String
        var connectionID: UUID?
        var connected: Bool
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            HStack(spacing: AppShellTokens.paddingM) {
                TextField("Name", text: $editor.name)
                    .textFieldStyle(.plain)
                    .scaledFont(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: 280)
                TextField("folder", text: $editor.folder)
                    .textFieldStyle(.plain)
                    .scaledFont(.system(size: 11.5))
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                    .frame(width: 120)
                Chip(label: editor.isWrite ? "writes" : "read-only", color: editor.isWrite ? DatabasesStyle.staging : DatabasesStyle.local, size: .compact)
                Spacer()
                authorLine
                Button("Open in Console") {
                    workspace.openConsole(title: editor.name, sql: editor.sql, connectionID: editor.connectionID, savedQueryID: query.id,
                                          parameterValues: editor.values)
                }
                Button("Save") { save() }
                    .keyboardShortcut(shortcutsActive ? KeyboardShortcut("s", modifiers: .command) : nil)
                    .disabled(!editor.isDirty)
                Menu {
                    Button("Copy SQL") { DatabasesStyle.copy(editor.sql) }
                    Button("Versions…") { showVersions = true }
                    Divider()
                    Button("Delete…", role: .destructive) { confirmDelete = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .controlSize(.small)
            TextField("Description (one line)", text: $editor.details)
                .textFieldStyle(.plain)
                .scaledFont(.callout)
                .foregroundStyle(AppShellTokens.secondaryInk)
            if let error = editor.error {
                Text(error).scaledFont(.caption).foregroundStyle(DatabasesStyle.prod)
            }
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
        .background(AppShellTokens.panelBackground, in: Rectangle())
        .solidPopover(isPresented: $showVersions, arrowEdge: .bottom) {
            SavedQueryVersionsView(editor: editor, onRestored: { showVersions = false })
        }
    }

    @ViewBuilder
    private var authorLine: some View {
        switch editor.original.author {
        case .agent:
            Button {
                showVersions = true
            } label: {
                Text("Edited by agent \(editor.original.author.label) · \(DatabasesStyle.relative(editor.original.updatedAt)) · View change")
                    .scaledFont(.caption)
                    .foregroundStyle(DatabasesStyle.keyword)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
        case .user:
            Text("by you · \(DatabasesStyle.relative(editor.original.updatedAt))")
                .scaledFont(.caption).foregroundStyle(AppShellTokens.tertiaryInk)
        }
    }

    // MARK: Parameters

    private var parametersPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Parameters").scaledFont(.headline)
                Spacer()
                Text("types from the server").scaledFont(.caption).foregroundStyle(AppShellTokens.tertiaryInk)
            }
            .padding(AppShellTokens.paddingL)
            Divider().opacity(0.4)
            ScrollView {
                VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
                    Picker("Runs on", selection: $editor.connectionID) {
                        Text("Pick a connection").tag(UUID?.none)
                        ForEach(connections) { c in Text("\(c.name) · \(c.database)").tag(UUID?.some(c.id)) }
                    }
                    .controlSize(.small)
                    if parameterNames.isEmpty {
                        Text("No parameters. Write :name or $1 in the SQL to ask for values at run time.")
                            .scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                    } else {
                        ParameterFields(names: parameterNames, types: types, values: $editor.values,
                                        schema: editor.connectionID.flatMap { store.schemas[$0] }, vertical: true)
                        presets
                    }
                }
                .padding(AppShellTokens.paddingL)
            }
            Divider().opacity(0.4)
            HStack {
                Button {
                    runNow()
                } label: {
                    Label(run.isRunning ? "Running…" : "Run", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(shortcutsActive ? KeyboardShortcut(.return, modifiers: .command) : nil)
                .disabled(connection == nil || run.isRunning)
                if run.isRunning, !run.awaitingApproval {
                    Button("Cancel") { run.cancel(store: store) }
                }
            }
            .padding(AppShellTokens.paddingL)
        }
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    /// The file's `@param` types, overridden by what the server says.
    private var types: [String: String] {
        var t: [String: String] = [:]
        for p in query.parameters { if let type = p.type { t[p.name] = type } }
        for (k, v) in run.parameterTypes { t[k] = v }
        return t
    }

    private var presets: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Presets").scaledFont(.caption.bold()).foregroundStyle(AppShellTokens.secondaryInk)
            ForEach(editor.presets) { preset in
                Button {
                    editor.values = preset.values
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(preset.name).scaledFont(.system(size: 12, weight: .medium))
                        Text(summary(preset)).scaledFont(.system(size: 10.5)).foregroundStyle(AppShellTokens.secondaryInk).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium).fill(DatabasesStyle.field))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Delete Preset", role: .destructive) { editor.deletePreset(preset.id, store: store, projectID: root.id) }
                }
            }
            if addingPreset {
                HStack {
                    TextField("Preset name", text: $newPreset)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addPreset)
                    Button("Add", action: addPreset).disabled(newPreset.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .controlSize(.small)
            } else {
                Button("+ Save current values as preset") { addingPreset = true }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
        }
    }

    private func summary(_ p: QueryPreset) -> String {
        parameterNames.map { name in
            let v = p.values[name] ?? nil
            return "\(ParameterFields.label(name))=\(v ?? "NULL")"
        }.joined(separator: " · ")
    }

    private func addPreset() {
        editor.savePreset(named: newPreset, store: store, projectID: root.id)
        newPreset = ""
        addingPreset = false
    }

    // MARK: Actions

    private func save() {
        guard let saved = editor.save(store: store, projectID: root.id) else { return }
        if saved.id != query.id {
            model.dropEditor(query.id)
            workspace.selectedSavedQueryID = saved.id
        }
    }

    private func runNow() {
        guard let connection else { return }
        let sql = editor.sql
        guard !SQLScript.split(sql).isEmpty else { return }
        run.start(sql, parameters: editor.values, connection: connection, store: store)
    }

    private func describe() async {
        guard let id = editor.connectionID, store.status[id]?.isConnected == true, !parameterNames.isEmpty else { return }
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard !Task.isCancelled else { return }
        var types: [String: String] = [:]
        for statement in SQLScript.split(editor.sql) where !SQLScript.parameters(statement).isEmpty {
            guard let params = try? await store.describeParameters(statement, on: id) else { continue }
            for p in params { if let t = p.type { types[p.name] = t } }
        }
        guard !Task.isCancelled else { return }
        run.parameterTypes = types
    }
}

/// Every earlier text of a saved query (yours and agents'), newest first,
/// with Restore (which keeps the current text as a version too).
struct SavedQueryVersionsView: View {
    @ObservedObject var editor: SavedQueryEditor
    let onRestored: () -> Void
    @EnvironmentObject private var store: DatabaseExplorerStore
    @State private var picked: Int64?

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if editor.versions.isEmpty {
                        Text("No earlier versions.").scaledFont(.callout).foregroundStyle(AppShellTokens.secondaryInk).padding()
                    }
                    ForEach(editor.versions) { v in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(v.author.label).scaledFont(.system(size: 12, weight: .medium))
                            Text(v.savedAt, format: .dateTime.month().day().hour().minute()).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium).fill(picked == v.id ? DatabasesStyle.selection : .clear))
                        .contentShape(Rectangle())
                        .onTapGesture { picked = v.id }
                    }
                }
                .padding(AppShellTokens.paddingS)
            }
            .frame(width: 190)
            Divider()
            VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
                if let v = editor.versions.first(where: { $0.id == picked }) {
                    Text("Before this change, the file was:").scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                    ReadOnlyCodeView(text: v.fileText)
                    HStack {
                        Spacer()
                        Button("Restore This Version") {
                            editor.restore(v, store: store)
                            onRestored()
                        }
                    }
                } else {
                    Text("Pick a version to see its text.").scaledFont(.callout).foregroundStyle(AppShellTokens.secondaryInk)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(AppShellTokens.paddingL)
        }
        .frame(width: 640, height: 400)
        .onAppear { picked = editor.versions.first?.id }
    }
}
