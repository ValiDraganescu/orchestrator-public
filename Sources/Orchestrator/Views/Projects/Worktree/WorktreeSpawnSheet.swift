import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// Modal sheet shown from the Live-zone Terminals menu's "New Worktree
/// Agent\u{2026}" item (and the worktree picker). The agent's engine is
/// pickable when more than one is installed and logged in; model and effort
/// come from the shared `ModelEffortPickers`, seeded with the "+" menu's
/// picks (`launch`) or the last configuration used; for Claude Code the
/// same launch switches as the New agent popover
/// (`ClaudeLaunchOptionsControls`, remembered app-wide). Spawns a worktree forked from the
/// project's pinned `defaultBranch` (ADR-0003: default-branch
/// exclusivity — no per-spawn override). Hoisted on `ProjectsDetail`
/// via `state.worktreeSpawnTarget`.
struct WorktreeSpawnSheet: View {
    @ObservedObject var root: RootProject
    /// The "+" menu's engine / model / effort; nil = the last used.
    var launch: AgentLaunchConfig? = nil
    let onDismiss: () -> Void
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var state: AppState
    @ObservedObject private var launchOptions = ClaudeLaunchOptionsStore.shared

    @State private var isWorking: Bool = false
    @State private var errorMessage: String?
    /// Set when the fork base couldn't be brought up to date with its
    /// remote: the button then reads "Create Anyway" and skips the sync.
    @State private var syncWarning: String?
    @State private var status: String?
    @State private var name: String = ""
    @State private var engines: [AgentAvailability] = []
    @State private var engine: AgentEngine = .claude
    @State private var model = ""
    @State private var effort = ""
    @FocusState private var nameFocused: Bool

    private var trimmedName: String? {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private var readiness: DefaultBranchReadiness {
        defaultBranchReadiness(
            defaultBranch: root.defaultBranch,
            localBranches: root.localBranches
        )
    }

    /// Mirrors the kanban play-button gating language (PRD_18 TASK_6)
    /// so both spawn paths surface the same disabled-affordance copy.
    /// `nil` → `.ready`, Create button is enabled.
    private var disabledReason: String? {
        switch readiness {
        case .ready:
            return nil
        case .unset:
            return "No default branch configured for this project — set one in the sidebar info pane."
        case .stale(let branch):
            return "Default branch '\(branch)' no longer exists locally — re-pick in the sidebar info pane."
        }
    }

    private var forkBase: String? {
        if case .ready(let branch) = readiness { return branch }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New worktree")
                .scaledFont(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text("Project")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text(root.cwd)
                    .scaledFont(.system(.caption, design: .monospaced))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Name (optional)")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                TextField("e.g. checkout-redesign", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFocused)
                    .onSubmit { if forkBase != nil && !isWorking { runSpawn() } }
            }

            if engines.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Agent")
                        .scaledFont(.caption)
                        .foregroundStyle(AppShellTokens.secondaryInk)
                    Picker("", selection: $engine) {
                        ForEach(engines, id: \.engine) { entry in
                            Label {
                                Text(entry.engine.label)
                            } icon: {
                                AgentEngineLogo(entry.engine.mark, size: 14)
                            }
                            .tag(entry.engine)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: engine) { _, new in
                        load(launch.flatMap { $0.engine == new ? $0 : nil }
                             ?? AgentLaunchRecentsStore.shared.quickStart(new))
                    }
                }
            }

            if AgentLaunchCatalog.supportsModel(engine) || AgentLaunchCatalog.supportsEffort(engine) {
                HStack(spacing: 12) {
                    ModelEffortPickers(engine: engine, model: $model, effort: $effort)
                }
                .controlSize(.small)
            }

            if engine == .claude {
                ClaudeLaunchOptionsControls(options: $launchOptions.options, model: model)
                    .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Fork from")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text(forkBase ?? "—")
                    .scaledFont(.system(.body, design: .monospaced))
                if let disabledReason {
                    Text(disabledReason)
                        .scaledFont(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Text(trimmedName == nil
                 ? "A new branch `worktree/<slug>-<short>` will be created from the project's default branch (first brought up to date with its remote) and checked out in a sibling folder. Cleanup always merges back into the same branch."
                 : "A new branch `worktree/<name>` will be created from the project's default branch (first brought up to date with its remote) and checked out in a sibling folder (a short suffix is added if that name is taken). Cleanup always merges back into the same branch.")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)

            if let status {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(status).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
            if let syncWarning {
                Text(syncWarning)
                    .scaledFont(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let errorMessage {
                Text(errorMessage)
                    .scaledFont(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel") { onDismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)
                Button(isWorking ? "Creating\u{2026}" : syncWarning == nil ? "Create Worktree" : "Create Anyway") {
                    if syncWarning == nil { syncThenSpawn() } else { runSpawn() }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(isWorking || forkBase == nil)
                .help(disabledReason ?? "")
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            root.refreshLocalBranches()
            nameFocused = true
            engines = AgentAvailability.checkAll(for: root).filter(\.isAvailable)
            let seed = launch.flatMap { l in engines.contains { $0.engine == l.engine } ? l : nil }
            engine = seed?.engine ?? engines.first?.engine ?? .claude
            load(seed ?? AgentLaunchRecentsStore.shared.quickStart(engine))
        }
    }

    private func load(_ config: AgentLaunchConfig) {
        model = config.model ?? ""
        effort = config.effort ?? ""
    }

    /// Bring the fork base up to date with its remote (off main: it
    /// fetches), then fork. A base that couldn't be updated stops here
    /// with the reason, so a stale fork is always a deliberate choice.
    private func syncThenSpawn() {
        guard let base = forkBase else { return }
        isWorking = true
        errorMessage = nil
        status = "Updating \(base) from remote\u{2026}"
        let repo = root.cwd
        Task {
            let sync = await Task.detached { Worktrees.syncBranchFromRemote(repoPath: repo, branch: base) }.value
            Log.info("WorktreeSpawn: \(sync.message(branch: base))")
            status = nil
            if sync.isCurrent {
                runSpawn()
            } else {
                isWorking = false
                syncWarning = sync.message(branch: base)
            }
        }
    }

    private func runSpawn() {
        guard let base = forkBase else { return }
        isWorking = true
        errorMessage = nil
        let config = AgentLaunchConfig(engine: engine, model: model, effort: effort)

        do {
            let session = try store.addWorktreeClaudeChild(
                ofRoot: root,
                hint: trimmedName,
                base: base,
                customTitle: trimmedName,
                model: config.model,
                effort: config.effort,
                engine: engine,
                exactName: trimmedName != nil,
                launchOptions: engine == .claude ? launchOptions.options : .standard
            )
            AgentLaunchRecentsStore.shared.record(config)
            isWorking = false
            // Route the selection to the new session so the user lands
            // on it immediately, with autoSelect: true.
            state.selectTerminalSession(session.id)
            onDismiss()
        } catch {
            let msg = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            isWorking = false
            errorMessage = msg
        }
    }
}
