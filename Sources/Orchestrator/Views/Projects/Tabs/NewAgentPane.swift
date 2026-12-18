import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// The "+" menu's New agent page: a focused picker with no agent list in
/// the way. The engine, its model and effort (`ModelEffortPickers`), for
/// Claude Code its launch switches (`ClaudeLaunchOptionsControls`: Code
/// Mode, channels, Chrome, permission mode; remembered app-wide), Start
/// (Return), the last three configurations used (one click each), then
/// From agent… / In a new worktree…, which carry the picks into their
/// sheets. Starts in the picked checkout.
struct NewAgentPane: View {
    @ObservedObject var root: RootProject
    /// Closes the popover, then runs the action (a sheet raised while the
    /// popover is up is dropped).
    let run: (@escaping () -> Void) -> Void
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore
    @ObservedObject private var recents = AgentLaunchRecentsStore.shared
    @ObservedObject private var launchOptions = ClaudeLaunchOptionsStore.shared

    @State private var engine: AgentEngine = .claude
    @State private var model = ""
    @State private var effort = ""
    @State private var seeded = false
    /// Probed in `.task` (the probe may resolve the login-shell PATH).
    @State private var availability: [AgentAvailability] = []
    @State private var presets: Set<String> = []
    /// The picked local model whose server doesn't answer (probed in
    /// `.task`): Start waits for it.
    @State private var serverDown: LocalModel?

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            HStack(spacing: AppShellTokens.paddingS) {
                ForEach(AgentEngine.allCases) { engineChoice($0) }
            }
            HStack(spacing: AppShellTokens.paddingM) {
                ModelEffortPickers(engine: engine, model: $model, effort: $effort)
            }
            .controlSize(.small)
            if engine == .claude {
                ClaudeLaunchOptionsControls(options: $launchOptions.options, model: model)
                    .controlSize(.small)
            }
            HStack {
                if let reason = status(engine)?.reason ?? serverDownReason {
                    Text(reason)
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
                Spacer()
                Button("Start \(engine.shortLabel)") { start(current) }
                    .disabled(serverDownReason != nil)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            Divider()
            sectionTitle("RECENT")
            recentRows
            Divider()
            FlowRow {
                CreateButton(title: "From agent\u{2026}", icon: .agent) {
                    let target = ProjectSpawnActions(root: root, store: store, state: state)
                        .target(available: availability.isEmpty ? AgentAvailability.checkAll(for: root) : availability,
                                launch: current)
                    run { state.newAgentTarget = target }
                }
                if root.isGitRepo {
                    CreateButton(title: "In a new worktree\u{2026}", icon: .agent) {
                        let launch = current
                        run {
                            state.worktreeSpawnLaunch = launch
                            state.worktreeSpawnTarget = root
                        }
                    }
                }
            }
        }
        .onAppear(perform: seed)
        .task(id: root.id) {
            availability = AgentAvailability.checkAll(for: root)
            presets = Set(NewAgentSheet.presetNames(projectRoot: root.cwd))
        }
        // The local model's server, asked every 2 s while it is down, so
        // Start comes back as soon as the server is up.
        .task(id: model) {
            serverDown = nil
            await Task.detached { LocalModels.reload() }.value
            // A model the app starts needs no server up front.
            guard engine == .claude, let local = LocalModels.named(model), !local.isManaged else { return }
            while !Task.isCancelled {
                let up = await local.isUp()
                if Task.isCancelled { return }
                serverDown = up ? nil : local
                if up { return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private var current: AgentLaunchConfig {
        AgentLaunchConfig(engine: engine, model: model, effort: effort)
    }

    private var serverDownReason: String? {
        guard engine == .claude, let serverDown, serverDown.name == model else { return nil }
        return "No server at \(serverDown.baseURL). Start the local model first."
    }

    private func status(_ engine: AgentEngine) -> AgentAvailability? {
        availability.first { $0.engine == engine }
    }

    /// Opens on the engine used last, with its last plain configuration.
    private func seed() {
        guard !seeded else { return }
        seeded = true
        pick(recents.recents.first?.engine ?? .claude)
    }

    private func pick(_ new: AgentEngine) {
        engine = new
        let config = recents.quickStart(new)
        model = config.model ?? ""
        effort = config.effort ?? ""
    }

    private func start(_ config: AgentLaunchConfig) {
        let actions = ProjectSpawnActions(root: root, store: store, state: state)
        run { actions.spawnAgentIfAvailable(config) }
    }

    // MARK: Pieces

    private func engineChoice(_ choice: AgentEngine) -> some View {
        let on = engine == choice
        let reason = status(choice)?.reason
        return Button {
            if engine != choice { pick(choice) }
        } label: {
            HStack(spacing: 6) {
                AgentEngineLogo(choice.mark, size: 13)
                Text(choice.label).scaledFont(.system(size: 11, weight: .semibold))
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                .fill(on ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                .strokeBorder(on ? Color.accentColor : Color.primary.opacity(0.10), lineWidth: 1))
            .opacity(reason == nil ? 1 : 0.55)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(reason ?? status(choice)?.account ?? choice.label)
    }

    @ViewBuilder
    private var recentRows: some View {
        if recents.recents.isEmpty {
            Text("The agents you start show up here.")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.tertiaryInk)
                .padding(.horizontal, AppShellTokens.paddingS)
        } else {
            VStack(spacing: 1) {
                ForEach(recents.recents, id: \.self) { config in
                    RecentLaunchRow(config: config, missingAgent: missingAgent(config),
                                    unavailable: status(config.engine)?.reason) {
                        start(config)
                    }
                }
            }
        }
    }

    /// An agent file this project doesn't have (known once probed).
    private func missingAgent(_ config: AgentLaunchConfig) -> Bool {
        guard let agent = config.agent, !availability.isEmpty else { return false }
        return !presets.contains(agent)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .scaledFont(.system(size: 9, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(AppShellTokens.tertiaryInk)
    }
}

/// One recent configuration: engine mark, model, effort (and agent file).
private struct RecentLaunchRow: View {
    let config: AgentLaunchConfig
    let missingAgent: Bool
    let unavailable: String?
    let action: () -> Void
    @State private var hovering = false

    private var disabledReason: String? {
        if let unavailable { return unavailable }
        if missingAgent, let agent = config.agent { return "This project has no \(agent) agent file." }
        return nil
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                AgentEngineLogo(config.engine.mark, size: 12)
                Text(config.model ?? "default model")
                    .scaledFont(.system(size: 11, weight: .semibold))
                Text(config.effort ?? "default effort")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                if let agent = config.agent {
                    Image(systemName: "sparkle")
                        .scaledFont(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.orange)
                    Text(agent)
                        .scaledFont(.system(size: 11))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, AppShellTokens.paddingS)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                .fill(hovering && disabledReason == nil ? Color.primary.opacity(0.08) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabledReason != nil)
        .opacity(disabledReason == nil ? 1 : 0.5)
        .onHover { hovering = $0 }
        .help(disabledReason ?? "Start \(config.engine.label): \(config.summary)")
    }
}
