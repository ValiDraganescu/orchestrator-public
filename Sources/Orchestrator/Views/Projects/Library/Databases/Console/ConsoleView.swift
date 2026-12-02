import SwiftUI
import OrchestratorCore
import OrchestratorDatabases
import OrchestratorSyntax
import OrchestratorUI

/// Screen 1's right side: console tabs over the selected tab (toolbar,
/// parameters, editor, results).
struct ConsoleView: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: DatabaseWorkspace
    let model: DatabasesPageModel
    let shortcutsActive: Bool

    var body: some View {
        VStack(spacing: 0) {
            ConsoleTabsBar(workspace: workspace, model: model)
            Divider().opacity(0.4)
            if let tab = workspace.selectedConsole {
                ConsoleTabView(root: root, workspace: workspace, model: model, run: model.run("console:\(tab.id.uuidString)"),
                               tab: tab, shortcutsActive: shortcutsActive)
                    .id(tab.id)
            } else {
                EmptyState(icon: "terminal", iconSize: 34, title: "No console open",
                           message: "A console runs SQL on one connection. ⌘↩ runs the selection, else the statement at the caret.") {
                    Button("New Console") { workspace.openConsole(connectionID: workspace.selectedConnectionID) }
                        .controlSize(.small)
                }
            }
        }
        .task(id: workspace.selectedConnectionID) {
            // A project's first visit starts with one console on the picked
            // connection; closing the last tab later leaves none.
            guard !model.seededConsole, workspace.selectedConnectionID != nil else { return }
            model.seededConsole = true
            if workspace.consoles.isEmpty { workspace.openConsole(connectionID: workspace.selectedConnectionID) }
        }
    }
}

/// One console tab. The editor's text is a local buffer (the editor only
/// takes text in when its document changes), written back to the
/// workspace 400 ms after typing stops and before every run, so typing
/// never republishes the workspace per keystroke.
struct ConsoleTabView: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: DatabaseWorkspace
    let model: DatabasesPageModel
    @ObservedObject var run: ConsoleRunModel
    let tab: ConsoleTab
    let shortcutsActive: Bool
    @EnvironmentObject private var store: DatabaseExplorerStore
    @State private var text: String
    @State private var parameterNames: [String]
    @State private var lastTarget: String?
    @State private var saving = false

    init(root: RootProject, workspace: DatabaseWorkspace, model: DatabasesPageModel, run: ConsoleRunModel, tab: ConsoleTab, shortcutsActive: Bool) {
        self.root = root
        self.workspace = workspace
        self.model = model
        self.run = run
        self.tab = tab
        self.shortcutsActive = shortcutsActive
        _text = State(initialValue: tab.sql)
        _parameterNames = State(initialValue: SQLScript.parameters(tab.sql))
    }

    private var connections: [DatabaseConnection] { store.connections[root.id] ?? [] }
    private var connection: DatabaseConnection? { tab.connectionID.flatMap { store.connection($0) } }
    private var key: String { "console:\(tab.id.uuidString)" }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if !parameterNames.isEmpty {
                ParameterFields(names: parameterNames, types: run.parameterTypes, values: values,
                                schema: connection.flatMap { store.schemas[$0.id] })
                    .padding(.horizontal, AppShellTokens.paddingL)
                    .padding(.vertical, AppShellTokens.paddingS)
                    .background(AppShellTokens.panelBackground, in: Rectangle())
            }
            if let sent = run.outcome?.sentText, sent.trimmingCharacters(in: .whitespacesAndNewlines) != lastTarget?.trimmingCharacters(in: .whitespacesAndNewlines) {
                sentStrip(sent)
            }
            VSplitView {
                CodeEditor(text: $text, language: .sql, documentVersion: 0, fontSize: 13)
                    .frame(minHeight: 90, idealHeight: 260)
                ResultsPane(run: run, connection: connection, key: key, onUseSQL: { sql in
                    text = sql
                })
                .frame(minHeight: 140)
            }
        }
        .task(id: text) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            let names = SQLScript.parameters(text)
            if names != parameterNames { parameterNames = names }
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            flush()
        }
        .task(id: DescribeKey(names: parameterNames, connectionID: tab.connectionID, connected: connection.map { store.status[$0.id]?.isConnected == true } ?? false)) {
            await describeParameters()
        }
        .onDisappear { flush() }
    }

    private struct DescribeKey: Equatable {
        var names: [String]
        var connectionID: UUID?
        var connected: Bool
    }

    private var values: Binding<[String: String?]> {
        Binding(
            get: { workspace.consoles.first { $0.id == tab.id }?.parameterValues ?? [:] },
            set: { v in workspace.updateConsole(tab.id) { $0.parameterValues = v } }
        )
    }

    private func flush() {
        if workspace.consoles.first(where: { $0.id == tab.id })?.sql != text {
            workspace.updateConsole(tab.id) { $0.sql = text }
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            if run.isRunning {
                Button {
                    run.cancel(store: store)
                } label: {
                    Label("Cancel", systemImage: "stop.fill")
                }
                .disabled(run.awaitingApproval)
                .help(run.awaitingApproval ? "Waiting for your answer in the approval sheet" : "Cancel the running statement")
                ProgressView().controlSize(.small)
            } else {
                Button {
                    runNow(all: false)
                } label: {
                    Label("Run", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(shortcutsActive ? KeyboardShortcut(.return, modifiers: .command) : nil)
                .help("⌘↩ runs the selection, else the statement at the caret")
                .disabled(connection == nil)
                Button("Run All") { runNow(all: true) }
                    .keyboardShortcut(shortcutsActive ? KeyboardShortcut(.return, modifiers: [.command, .shift]) : nil)
                    .help("⇧⌘↩ runs the whole console")
                    .disabled(connection == nil)
            }
            connectionPicker
            Menu {
                ForEach(ConsoleRunModel.rowLimits, id: \.self) { n in
                    Button { run.rowLimit = n } label: {
                        if run.rowLimit == n { Label("\(n) rows", systemImage: "checkmark") } else { Text("\(n) rows") }
                    }
                }
            } label: {
                Text("Limit \(run.rowLimit)").scaledFont(.system(size: 12))
            }
            .fixedSize()
            Text("⌘↩ selection, else statement at caret")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.tertiaryInk)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("Save…") { flush(); saving = true }
                .keyboardShortcut(shortcutsActive ? KeyboardShortcut("s", modifiers: .command) : nil)
                .solidPopover(isPresented: $saving, arrowEdge: .bottom) {
                    SaveConsoleQueryPopover(root: root, workspace: workspace, tab: tab, sql: text, connection: connection) { saving = false }
                }
            if store.sendToDBAgent != nil {
                Button {
                    sendToAgent()
                } label: {
                    Label("Send to DB agent", systemImage: "sparkles")
                }
                .keyboardShortcut(shortcutsActive ? KeyboardShortcut("k", modifiers: .command) : nil)
                .help("⌘K sends the selection (or the whole console) to the DB agent")
            }
        }
        .controlSize(.small)
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingS)
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    private var connectionPicker: some View {
        Picker("", selection: Binding(
            get: { tab.connectionID },
            set: { id in
                workspace.updateConsole(tab.id) { $0.connectionID = id }
                if let id {
                    workspace.selectedConnectionID = id
                    if store.status[id]?.isConnected != true { store.connect(id) }
                }
            }
        )) {
            Text("No connection").tag(UUID?.none)
            ForEach(connections) { c in
                Text("\(c.name) · \(c.database)").tag(UUID?.some(c.id))
            }
        }
        .labelsHidden()
        .frame(maxWidth: 200)
    }

    private func sentStrip(_ sent: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("Sent").scaledFont(.caption.bold()).foregroundStyle(AppShellTokens.secondaryInk)
            Text(sent.replacingOccurrences(of: "\n", with: " "))
                .scaledFont(.system(size: 11, design: .monospaced))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .lineLimit(2)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            IconButton(symbol: "doc.on.doc", help: "Copy the text sent") { DatabasesStyle.copy(sent) }
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, 4)
        .background(DatabasesStyle.field)
    }

    // MARK: Actions

    private func runNow(all: Bool) {
        flush()
        guard let connection else { return }
        let target: EditorCaret.Target = all ? .all(text) : EditorCaret.target(in: text)
        let sql = target.sql
        guard !SQLScript.split(sql).isEmpty else { return }
        lastTarget = sql
        let values = workspace.consoles.first { $0.id == tab.id }?.parameterValues ?? [:]
        run.start(sql, parameters: values, connection: connection, store: store)
    }

    private func sendToAgent() {
        flush()
        let target = EditorCaret.target(in: text)
        let sql: String
        if case .selection(let s) = target { sql = s } else { sql = text }
        guard !sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            store.openDBAgent?(root.id)
            return
        }
        var message = "From my console"
        if let connection { message += " (connection \(connection.name) · \(connection.database), \(connection.environment.title))" }
        message += ":\n\n```sql\n\(sql)\n```"
        if let error = run.messages.last(where: { $0.level == .error }) { message += "\n\nLast error: \(error.text)" }
        store.sendToDBAgent?(root.id, message)
    }

    private func describeParameters() async {
        guard !parameterNames.isEmpty, let connection, store.status[connection.id]?.isConnected == true else { return }
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard !Task.isCancelled else { return }
        var types: [String: String] = [:]
        for statement in SQLScript.split(text) where !SQLScript.parameters(statement).isEmpty {
            guard let params = try? await store.describeParameters(statement, on: connection.id) else { continue }
            for p in params { if let t = p.type { types[p.name] = t } }
        }
        guard !Task.isCancelled else { return }
        run.parameterTypes = types
    }
}

/// "Save…": the tab's SQL as a saved query (`.orchestrator/queries/`), or
/// over the saved query it was opened from.
struct SaveConsoleQueryPopover: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: DatabaseWorkspace
    let tab: ConsoleTab
    let sql: String
    let connection: DatabaseConnection?
    let done: () -> Void
    @EnvironmentObject private var store: DatabaseExplorerStore
    @State private var name = ""
    @State private var folder = ""
    @State private var error: String?

    private var existing: SavedQuery? { tab.savedQueryID.flatMap { id in store.savedQueries[root.id]?.first { $0.id == id } } }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            Text(existing == nil ? "Save as a saved query" : "Save the saved query").scaledFont(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
            TextField("Folder (optional)", text: $folder).textFieldStyle(.roundedBorder)
            Text("Written to .orchestrator/queries/ in the project; it travels with the repo.")
                .scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
            if let error { Text(error).scaledFont(.caption).foregroundStyle(DatabasesStyle.prod) }
            HStack {
                if existing != nil {
                    Button("Save as New") { save(asNew: true) }
                }
                Spacer()
                Button("Cancel", action: done)
                Button("Save") { save(asNew: false) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(AppShellTokens.paddingL)
        .frame(width: 320)
        .onAppear {
            name = existing?.name ?? (tab.title.hasPrefix("console ") ? "" : tab.title)
            folder = existing?.folder ?? ""
        }
    }

    private func save(asNew: Bool) {
        var query = (asNew ? nil : existing) ?? SavedQuery(id: "", name: name, sql: sql)
        query.name = name
        query.folder = folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : folder
        query.sql = sql
        if query.connectionName == nil { query.connectionName = connection?.name }
        do {
            let saved = try store.writeQuery(query, projectID: root.id, author: .user)
            workspace.updateConsole(tab.id) {
                $0.savedQueryID = saved.id
                $0.title = saved.name
            }
            done()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
