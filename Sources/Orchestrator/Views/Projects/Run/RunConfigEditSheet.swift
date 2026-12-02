import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// Modal sheet for creating a new run configuration OR editing an
/// existing one. Hoisted on `ProjectsDetail` per CLAUDE.md → "Sheet
/// hoisting" — `state.runConfigEditTarget` is the anchor.
///
/// The form is a typed editor (Name, Command, Working Directory, Ports,
/// Environment: one of the project's env sets plus ad hoc variables over it)
/// committed on Save rather than
/// debounced. New configs use `RunConfigStore.create`; edits use
/// `update` plus a `rename` when the name field changed.
struct RunConfigEditSheet: View {
    let target: RunConfigEditTarget
    let onDismiss: () -> Void
    @EnvironmentObject private var configStore: RunConfigStore
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var state: AppState

    @State private var name: String = ""
    @State private var command: String = ""
    @State private var cwd: String = ""
    @State private var portsText: String = ""
    @State private var envRows: [EnvRow] = []
    /// `RunConfig.envSet`: nil = the project's active set.
    @State private var envSet: String?
    @State private var nameError: String?
    @State private var commandError: String?
    @State private var portsError: String?
    @State private var lastError: String?
    @State private var originalName: String = ""

    enum NewTab: Hashable { case tasks, custom }
    @State private var tab: NewTab = .custom
    @State private var taskLoad: ProjectTaskLoad = .loading
    @State private var selectedTask: String?

    private var isNew: Bool {
        if case .new = target { return true }
        return false
    }

    private var newProjectPath: String? {
        if case .new(let path) = target { return path }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(isNew ? "New Run Configuration" : "Edit Run Configuration")
                    .scaledFont(.headline)
                Spacer()
            }
            if isNew {
                tabSwitcher
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if isNew && tab == .tasks {
                        NewRunConfigTasksBranch(
                            load: taskLoad,
                            selectedTask: $selectedTask,
                            onSelect: applyTaskSelection
                        )
                        if selectedTask != nil {
                            nameField
                            commandField
                            cwdField
                            portsField
                            environmentSection
                            envSection
                        }
                    } else {
                        nameField
                        commandField
                        cwdField
                        portsField
                        environmentSection
                        envSection
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(minHeight: 280, maxHeight: 440)

            if let lastError {
                Text(lastError)
                    .scaledFont(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if !isNew {
                    Button(role: .destructive) { confirmDelete() } label: {
                        Text("Delete\u{2026}")
                    }
                }
                Spacer()
                Button("Cancel") { onDismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!isValid)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear(perform: load)
    }

    // MARK: Tab switcher

    private var tabSwitcher: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            tabButton(.tasks, label: "From project")
            tabButton(.custom, label: "Custom command")
            Spacer()
        }
    }

    private func tabButton(_ which: NewTab, label: String) -> some View {
        let selected = tab == which
        let scriptsDisabledReason: String? = {
            guard which == .tasks else { return nil }
            if case .none(let reason) = taskLoad { return reason }
            return nil
        }()
        let disabled = scriptsDisabledReason != nil
        return Button {
            tab = which
        } label: {
            Text(label)
                .scaledFont(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1, style: .continuous)
                        .fill(selected ? Color.primary.opacity(0.10) : Color.primary.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1, style: .continuous)
                        .stroke(Color.primary.opacity(selected ? 0.16 : 0.08), lineWidth: AppShellTokens.cardStrokeWidth)
                )
                .contentShape(Rectangle())
                .opacity(disabled ? 0.45 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(scriptsDisabledReason ?? "")
    }

    // MARK: Fields

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Name")
                .scaledFont(.subheadline.bold())
            TextField("name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onChange(of: name) { _, _ in validateName() }
            Text("Letters, digits, '.', '_', '-'. The on-disk filename follows.")
                .scaledFont(.caption2)
                .foregroundStyle(AppShellTokens.secondaryInk)
            if let nameError {
                Text(nameError).scaledFont(.caption2).foregroundStyle(.red)
            }
        }
    }

    private var commandField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Command")
                .scaledFont(.subheadline.bold())
            TextEditor(text: $command)
                .scaledFont(.system(size: 13).monospaced())
                .frame(minHeight: 80)
                .padding(4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                )
                .scrollContentBackground(.hidden)
                .onChange(of: command) { _, _ in validateCommand() }
            Text("Fed verbatim into the project's login shell.")
                .scaledFont(.caption2)
                .foregroundStyle(AppShellTokens.secondaryInk)
            if let commandError {
                Text(commandError).scaledFont(.caption2).foregroundStyle(.red)
            }
        }
    }

    private var cwdField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Working Directory")
                .scaledFont(.subheadline.bold())
            TextField("Project root", text: $cwd)
                .textFieldStyle(.roundedBorder)
            Text("Blank = project root. Relative paths resolve under the project root; absolute paths used as-is.")
                .scaledFont(.caption2)
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
    }

    private var portsField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Ports")
                .scaledFont(.subheadline.bold())
            TextField("e.g. 4102, 5273", text: $portsText)
                .textFieldStyle(.roundedBorder)
                .onChange(of: portsText) { _, _ in validatePorts() }
            Text("Optional. Comma-separated ports this run binds. Surfaces subdomain links immediately on spawn; lsof detection fills in anything you don't declare.")
                .scaledFont(.caption2)
                .foregroundStyle(AppShellTokens.secondaryInk)
            if let portsError {
                Text(portsError).scaledFont(.caption2).foregroundStyle(.red)
            }
        }
    }

    private var projectPath: String {
        switch target {
        case .new(let path): return path
        case .edit(let path, _): return path
        }
    }

    private var projectRoot: RootProject? {
        store.roots.first { $0.cwd == projectPath }
    }

    private var activeSetName: String? {
        projectRoot.flatMap { $0.envSet($0.activeEnvSetID)?.name }
    }

    /// Which of the project's env sets the run starts with. Only the name
    /// is saved in the config (the file is committed); the values stay in
    /// the Keychain.
    private var environmentSection: some View {
        let sets = projectRoot?.envSets ?? []
        let missing = envSet.map { $0 != RunConfig.noEnvSet && projectRoot?.envSet(named: $0) == nil } ?? false
        return VStack(alignment: .leading, spacing: 4) {
            Text("Environment")
                .scaledFont(.subheadline.bold())
            Picker("", selection: $envSet) {
                Text(activeSetName.map { "Project\u{2019}s active set (\($0))" } ?? "Project\u{2019}s active set (none now)")
                    .tag(String?.none)
                Text("None").tag(String?.some(RunConfig.noEnvSet))
                if !sets.isEmpty { Divider() }
                ForEach(sets) { set in
                    Text(set.name).tag(String?.some(set.name))
                }
                if missing, let envSet {
                    Text("\(envSet) (not in this project)").tag(String?.some(envSet))
                }
            }
            .labelsHidden()
            .frame(maxWidth: 320, alignment: .leading)
            Text(missing
                 ? "This project has no environment by that name, so the run gets none of its variables. Add it in Project \u{25B8} Environment \u{25B8} Manage Environment Sets\u{2026}"
                 : "Its variables (typed, or taken from Passwords) reach the run's process. Manage them in Project \u{25B8} Environment \u{25B8} Manage Environment Sets\u{2026}")
                .scaledFont(.caption2)
                .foregroundStyle(missing ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var envSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Ad hoc Variables")
                    .scaledFont(.subheadline.bold())
                Spacer()
                Button {
                    envRows.append(EnvRow(key: "", value: ""))
                } label: {
                    Label("Add", systemImage: "plus")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Add env variable")
            }
            if envRows.isEmpty {
                Text("None. Variables added here override the environment\u{2019}s of the same name. They're saved in the config file, which is committed: keep secrets in an environment.")
                    .scaledFont(.caption2)
                    .foregroundStyle(AppShellTokens.secondaryInk)
            } else {
                ForEach($envRows) { $row in
                    HStack(spacing: 6) {
                        TextField("KEY", text: $row.key)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 180)
                        TextField("value", text: $row.value)
                            .textFieldStyle(.roundedBorder)
                        Button {
                            envRows.removeAll { $0.id == row.id }
                        } label: {
                            Image(systemName: "minus.circle")
                                .foregroundStyle(AppShellTokens.secondaryInk)
                        }
                        .buttonStyle(.plain)
                        .help("Remove")
                    }
                }
            }
        }
    }

    // MARK: Load / validate / save

    private func load() {
        switch target {
        case .new(let projectPath):
            name = ""
            command = ""
            cwd = ""
            portsText = ""
            envRows = []
            envSet = nil
            originalName = ""
            taskLoad = .loading
            selectedTask = nil
            tab = .custom
            loadTasksInBackground(projectPath: projectPath)
        case .edit(let projectPath, let configName):
            originalName = configName
            do {
                let cfg = try configStore.read(projectRoot: projectPath, name: configName)
                name = cfg.name
                command = cfg.command
                cwd = cfg.cwd ?? ""
                portsText = (cfg.ports ?? []).map(String.init).joined(separator: ", ")
                envSet = cfg.envSet
                envRows = (cfg.env ?? [:])
                    .map { EnvRow(key: $0.key, value: $0.value) }
                    .sorted { $0.key < $1.key }
            } catch {
                lastError = "Failed to load: \(error.localizedDescription)"
            }
        }
        validateName()
        validateCommand()
        validatePorts()
    }

    private var isValid: Bool {
        if isNew && tab == .tasks && selectedTask == nil { return false }
        return nameError == nil
            && commandError == nil
            && portsError == nil
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: From-project branch

    /// Read the project root's task files off the main actor, then hop back
    /// to apply the result. Mutating `@Published` state from inside `body`
    /// is the crash pattern CLAUDE.md calls out — the task indirection
    /// guarantees we land on the main actor *after* the body completes.
    private func loadTasksInBackground(projectPath: String) {
        Task.detached(priority: .userInitiated) {
            let tasks = ProjectScripts.detect(projectRoot: projectPath)
            await MainActor.run {
                self.taskLoad = tasks.isEmpty
                    ? .none(reason: "No package.json, Makefile, justfile, Taskfile or other build file at the project root.")
                    : .loaded(tasks)
                if !tasks.isEmpty { self.tab = .tasks }
            }
        }
    }

    /// Picked a task: name and command filled in (`make build`,
    /// `pnpm run dev`, …). Both stay editable.
    private func applyTaskSelection(_ task: ProjectScript) {
        selectedTask = task.id
        name = task.name
        command = task.command
        validateName()
        validateCommand()
    }

    private func validateName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            nameError = "Name cannot be empty."
            return
        }
        do {
            try RunConfigStore.validateName(trimmed)
            nameError = nil
        } catch {
            nameError = "Invalid name (allowed: letters, digits, '.', '_', '-')."
        }
    }

    private func validateCommand() {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        commandError = trimmed.isEmpty ? "Command cannot be empty." : nil
    }

    private func validatePorts() {
        let trimmed = portsText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            portsError = nil
            return
        }
        for raw in trimmed.split(separator: ",") {
            let token = raw.trimmingCharacters(in: .whitespaces)
            guard let port = Int(token), port > 0, port <= 65535 else {
                portsError = "Ports must be comma-separated integers in 1..65535."
                return
            }
        }
        portsError = nil
    }

    private func parsedPorts() -> [Int]? {
        let trimmed = portsText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        var seen = Set<Int>()
        var out: [Int] = []
        for raw in trimmed.split(separator: ",") {
            let token = raw.trimmingCharacters(in: .whitespaces)
            guard let port = Int(token), port > 0, port <= 65535 else { continue }
            if seen.insert(port).inserted { out.append(port) }
        }
        return out.isEmpty ? nil : out
    }

    private func save() {
        validateName()
        validateCommand()
        validatePorts()
        guard isValid else { return }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCwd = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        let envDict = Dictionary(envRows
            .filter { !$0.key.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { ($0.key, $0.value) }, uniquingKeysWith: { _, last in last })

        let cfg = RunConfig(
            name: trimmedName,
            command: command.trimmingCharacters(in: .whitespacesAndNewlines),
            cwd: trimmedCwd.isEmpty ? nil : trimmedCwd,
            env: envDict.isEmpty ? nil : envDict,
            envSet: envSet,
            ports: parsedPorts()
        )

        do {
            switch target {
            case .new(let projectPath):
                _ = try configStore.create(projectRoot: projectPath, config: cfg)
                state.selectRunConfig(trimmedName)
            case .edit(let projectPath, _):
                if trimmedName != originalName {
                    _ = try configStore.rename(projectRoot: projectPath, oldName: originalName, newName: trimmedName)
                    if let root = store.roots.first(where: { $0.cwd == projectPath }) {
                        root.renameRunTab(from: originalName, to: trimmedName)
                        store.scheduleSave()
                    }
                }
                _ = try configStore.update(projectRoot: projectPath, config: cfg)
                state.selectRunConfig(trimmedName)
            }
            onDismiss()
        } catch RunConfigError.alreadyExists {
            lastError = "A run configuration named \(trimmedName) already exists."
        } catch {
            lastError = "Save failed: \(error.localizedDescription)"
        }
    }

    private func confirmDelete() {
        guard case .edit(let projectPath, let configName) = target else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete run configuration \(configName)?"
        alert.informativeText = "The configuration file will be removed from disk. Any running session for this config will be stopped."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        for run in store.runSessions(forProjectRoot: projectPath, configName: configName) {
            store.stopRun(projectRoot: projectPath, configName: configName, checkout: run.checkoutPath)
            store.dismissRun(projectRoot: projectPath, configName: configName, checkout: run.checkoutPath)
        }
        try? configStore.delete(projectRoot: projectPath, name: configName)
        if state.selectedRunConfigName == configName {
            state.selectRunConfig(nil)
        }
        onDismiss()
    }
}

struct EnvRow: Identifiable {
    let id: UUID
    var key: String
    var value: String

    init(id: UUID = UUID(), key: String, value: String) {
        self.id = id
        self.key = key
        self.value = value
    }
}
