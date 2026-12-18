import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorCore
import OrchestratorSecurity

/// The content pane with nothing selected in the picked checkout. A
/// card names the checkout (icon, branch, path, pending changes,
/// ahead/behind, the vulnerabilities its dependency changes bring in), then
/// everything that can start there: an agent on each engine, a shell, the
/// project's runs on this checkout, and where else to open it.
struct CheckoutEmptyView: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: ProjectWorkspaceUI
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var configStore: RunConfigStore
    @ObservedObject private var recents = AgentLaunchRecentsStore.shared
    /// Probed when the screen shows: the probe may resolve the login-shell
    /// PATH, so never from `body`.
    @State private var availability: [AgentAvailability] = []
    @State private var editors: [OpenInEditors.Entry] = []
    @State private var nativeTerminal: OpenInEditors.Entry?

    var body: some View {
        let choice = self.choice
        let path = WorktreePicker.path(of: choice, root: root)
        ScrollView {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingXL) {
                CheckoutCard(root: root, choice: choice, path: path, changes: workspace.gitChanges(for: path))
                headline(choice)
                section("Start an agent") {
                    // Neighbouring glass tiles share one container.
                    GlassBarRow(spacing: AppShellTokens.paddingM) {
                        ForEach(AgentEngine.allCases, id: \.self) { engine in
                            engineTile(engine)
                        }
                        ActionTile(title: "From agent\u{2026}", subtitle: "Agent file, model, effort", icon: .symbol("sparkle", .orange)) {
                            state.newAgentTarget = actions.target(available: availability)
                        }
                    }
                }
                section("Terminal") {
                    GlassBarRow(spacing: AppShellTokens.paddingM) {
                        ActionTile(title: "Shell here", subtitle: shortPath(path), icon: .symbol("terminal", .secondary)) {
                            actions.spawnShell()
                        }
                        if let terminal = nativeTerminal {
                            ActionTile(title: "\(terminal.name) window", subtitle: "Outside Orchestrator", icon: .app(terminal.appURL)) {
                                actions.openNativeTerminal()
                            }
                        }
                    }
                }
                runsSection
                openInRow(path)
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, AppShellTokens.paddingXL)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity)
        }
        .task(id: root.id) {
            availability = AgentAvailability.checkAll(for: root)
            editors = OpenInEditors.installed()
            nativeTerminal = OpenInEditors.nativeTerminal()
        }
    }

    private var actions: ProjectSpawnActions {
        ProjectSpawnActions(root: root, store: store, state: state)
    }

    private var choice: WorktreeChoice {
        let choices = WorktreeChoices.choices(for: root)
        let scope = WorktreeChoices.resolved(state.worktreeScope, in: choices)
        return choices.first { $0.scope == scope } ?? choices[0]
    }

    // MARK: Pieces

    @ViewBuilder
    private func headline(_ choice: WorktreeChoice) -> some View {
        let name = choice.scope == .main ? "the main checkout" : choice.name
        VStack(alignment: .leading, spacing: 4) {
            Text(choice.agents.isEmpty ? "No agents in \(name) yet" : "Nothing open")
                .scaledFont(.system(size: 20, weight: .semibold))
            Text(choice.agents.isEmpty
                 ? "Everything you start here runs in this checkout."
                 : "Pick a tab above, or start something new in this checkout.")
                .scaledFont(.system(size: 12))
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            Text(title.uppercased())
                .scaledFont(.system(size: 9, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(AppShellTokens.tertiaryInk)
            content()
        }
    }

    private func engineTile(_ engine: AgentEngine) -> some View {
        let status = availability.first { $0.engine == engine }
        // A one-click start: the last plain configuration on this engine
        // (else its defaults), named on the tile. From agent… picks.
        let config = recents.quickStart(engine)
        let subtitle: String = {
            guard let status else { return "Checking\u{2026}" }
            if let reason = status.reason { return reason }
            let who = status.account ?? status.profileName
            return [config.summary, who].compactMap { $0 }.joined(separator: " \u{00B7} ")
        }()
        return ActionTile(title: engine.label, subtitle: subtitle, icon: .engine(engine),
                          enabled: status?.isAvailable ?? true) {
            actions.quickStartAgent(engine)
        }
    }

    @ViewBuilder
    private var runsSection: some View {
        let entries = configStore.snapshot(forProjectPath: root.cwd)
        section("Runs on this checkout") {
            VStack(spacing: 0) {
                ForEach(entries, id: \.ref.id) { entry in
                    CheckoutRunRow(
                        entry: entry,
                        actions: RunConfigActions(config: entry.config, projectPath: root.cwd, checkout: state.runCheckout,
                                                  store: store, configStore: configStore, state: state)
                    )
                    Divider().opacity(0.5)
                }
                Button {
                    state.runConfigEditTarget = .new(projectPath: root.cwd)
                } label: {
                    Label("New run configuration\u{2026}", systemImage: "plus")
                        .scaledFont(.system(size: 12))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, AppShellTokens.paddingM)
                        .padding(.vertical, AppShellTokens.paddingS)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppShellTokens.secondaryInk)
            }
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
        }
    }

    private func openInRow(_ path: String) -> some View {
        HStack(spacing: AppShellTokens.paddingS) {
            Text("Open in")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
            AppIconButton(name: "Finder", appURL: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")) {
                OpenInEditors.openInFinder(path)
            }
            ForEach(editors, id: \.bundleID) { editor in
                AppIconButton(name: editor.name, appURL: editor.appURL) {
                    OpenInEditors.open(path: path, with: editor)
                }
            }
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
                workspace.lastAction = "Copied \(shortPath(path))"
            } label: {
                Label("Copy Path", systemImage: "doc.on.doc")
            }
            Button {
                state.openToolWindow = .treemap
            } label: {
                Label("Treemap", systemImage: "rectangle.3.group")
            }
            .help("Treemap (\u{2325}\u{2318}T)")
        }
        .buttonStyle(.borderless)
        .scaledFont(.system(size: 11))
    }

    private func shortPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

/// The checkout's identity and state.
private struct CheckoutCard: View {
    @ObservedObject var root: RootProject
    let choice: WorktreeChoice
    let path: String
    @ObservedObject var changes: GitChangesModel
    @EnvironmentObject private var security: SecurityStore

    var body: some View {
        let set = changes.set
        let introduced = security.checkoutDeltas[path]?.introduced.count ?? 0
        HStack(alignment: .top, spacing: AppShellTokens.paddingL) {
            ScopeSwatch(color: choice.color, symbol: choice.symbol, image: choice.image, size: 44)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: AppShellTokens.paddingS) {
                    Text(choice.name)
                        .scaledFont(.system(size: 15, weight: .semibold))
                    if choice.scope != .main {
                        Chip(label: "worktree", color: choice.color ?? .secondary, size: .compact)
                    }
                }
                if let branch = choice.branch {
                    Label(branch, systemImage: "arrow.triangle.branch")
                        .scaledFont(.system(size: 12, design: .monospaced))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                Text(path)
                    .scaledFont(.system(size: 11, design: .monospaced))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                HStack(spacing: AppShellTokens.paddingS) {
                    if set.fileCount > 0 {
                        stat("\(set.fileCount) changed", color: .orange, symbol: "pencil")
                        stat("+\(set.added) \u{2212}\(set.deleted)", color: .secondary, symbol: nil)
                    } else if changes.lastRefresh != nil {
                        stat("Clean", color: .green, symbol: "checkmark")
                    }
                    if let ahead = set.ahead, let behind = set.behind, ahead + behind > 0 {
                        stat("\u{2191}\(ahead) \u{2193}\(behind)", color: .secondary, symbol: nil)
                    }
                    if introduced > 0 {
                        stat("\(introduced) new vulnerabilit\(introduced == 1 ? "y" : "ies")", color: .red, symbol: "exclamationmark.shield.fill")
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(AppShellTokens.paddingL)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .strokeBorder((choice.color ?? Color.primary).opacity(0.25), lineWidth: 1)
        )
        .contextMenu { WorktreeMenuItems(root: root, choice: choice) }
        .task(id: path) { changes.refresh() }
    }

    private func stat(_ text: String, color: Color, symbol: String?) -> some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol) }
            Text(text).monospacedDigit()
        }
        .scaledFont(.system(size: 10, weight: .semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(color.opacity(0.12)))
    }
}

/// A large button: icon, title, one line under it.
private struct ActionTile: View {
    enum Icon {
        case engine(AgentEngine)
        case symbol(String, Color)
        case app(URL)
    }

    let title: String
    let subtitle: String
    let icon: Icon
    var enabled = true
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                iconView.frame(width: 22, height: 22)
                Text(title)
                    .scaledFont(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
            .padding(AppShellTokens.paddingM)
            .opacity(enabled ? 1 : 0.55)
            .contentShape(RoundedRectangle(cornerRadius: AppShellTokens.radiusSheet, style: .continuous))
        }
        .buttonStyle(.plain)
        // A start action floating on the window's ground: the system's
        // interactive glass (it answers the pointer itself).
        .glassEffect(.regular.interactive(enabled), in: RoundedRectangle(cornerRadius: AppShellTokens.radiusSheet, style: .continuous))
        .help(subtitle)
    }

    @ViewBuilder
    private var iconView: some View {
        switch icon {
        case .engine(let engine):
            AgentEngineLogo(engine.mark, size: 20)
        case .symbol(let name, let color):
            Image(systemName: name)
                .scaledFont(.system(size: 17, weight: .semibold))
                .foregroundStyle(color)
        case .app(let url):
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .interpolation(.high)
        }
    }
}

/// A run configuration with its status on this checkout and Run / Stop.
private struct CheckoutRunRow: View {
    let entry: RunConfigEntry
    let actions: RunConfigActions

    var body: some View {
        RunSessionStatusObserver(run: actions.run) {
            HStack(spacing: AppShellTokens.paddingM) {
                RunStatusDot(status: actions.run?.status ?? .idle)
                Button {
                    actions.state.selectRunConfig(entry.config.name)
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.config.name)
                            .scaledFont(.system(size: 12, weight: .semibold))
                        Text(entry.config.command)
                            .scaledFont(.system(size: 10, design: .monospaced))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button(actions.isLive ? "Stop" : "Run") {
                    if actions.isLive { actions.stop() } else { actions.start() }
                }
                .controlSize(.small)
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, AppShellTokens.paddingS)
            .contextMenu { RunConfigMenuItems(actions: actions, ref: entry.ref) }
        }
    }
}

/// An app's icon as a small button.
private struct AppIconButton: View {
    let name: String
    let appURL: URL
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .help(name)
    }
}
