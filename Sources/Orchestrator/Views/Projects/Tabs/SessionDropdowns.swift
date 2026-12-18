import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// The project's plain terminals, one dropdown at the end of the session
/// tabs. Like a JetBrains run selector, the pill shows the selected
/// terminal, else the one last opened (`ProjectNavigation.lastTerminal`),
/// in three parts: its Start / Stop button (resume a paused shell,
/// interrupt a running command), its name (opens it) and the chevron
/// (opens the list). With no terminal remembered it reads "Terminals" and
/// their count, and a click anywhere opens the list. The popover lists
/// every terminal (click to open, right-click for `ShellSessionMenuItems`,
/// rename in place) over Shell here and a native terminal window.
struct TerminalsDropdown: View {
    @ObservedObject var root: RootProject
    let actions: ProjectSpawnActions
    @EnvironmentObject private var state: AppState
    @State private var open = false

    var body: some View {
        // Favorites are tabs beside the agents, not rows here.
        let shells = SessionTabs.shells(in: root.children).filter { !root.isFavoriteTab($0.id.uuidString) }
        let selected = shells.first { $0.id == state.selectedSessionID }
        let current = selected ?? state.navigation.lastTerminal.flatMap { id in shells.first { $0.id == id } }
        Group {
            if let current {
                SplitTabChrome(isSelected: selected != nil,
                               help: current.cwd.map { "\(current.displayTitle)\n\($0)" } ?? current.displayTitle,
                               onTap: { state.selectTerminalSession(current.id) },
                               onChevron: { open.toggle() }) {
                    ShellPillAction(session: current)
                } label: {
                    SelectedSessionName(session: current)
                }
            } else {
                TabChrome(isSelected: false, onTap: { open.toggle() }) {
                    Image(systemName: "terminal")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(Color.primary.opacity(0.85))
                    DropdownTitle(title: "Terminals", count: shells.count)
                    DropdownChevron()
                }
                .help("Terminals")
            }
        }
        .solidPopover(isPresented: $open, arrowEdge: .bottom) {
            DropdownList(isEmpty: shells.isEmpty, emptyText: "No terminals", rowCount: shells.count) {
                ForEach(shells) { shell in
                    SessionListRow(session: shell, isAgent: false, isSelected: shell.id == selected?.id) {
                        state.selectTerminalSession(shell.id)
                        open = false
                    }
                    .contextMenu { ShellSessionMenuItems(session: shell, actions: actions) }
                }
            } footer: {
                PickerActionRow("Shell Here", icon: "terminal") { run { actions.spawnShell() } }
                PickerActionRow("\(OpenInEditors.nativeTerminal()?.name ?? "Terminal") Window", icon: "macwindow") {
                    run { actions.openNativeTerminal() }
                }
            }
        }
    }

    /// Closes the popover first, then acts.
    private func run(_ action: @escaping () -> Void) {
        open = false
        DispatchQueue.main.async(execute: action)
    }
}

/// The terminal pill's leading button: Start on a paused shell (a fresh
/// shell in its cwd, not selected), Stop while a command runs (SIGINT, as
/// ⌃C), and the terminal mark with its running dot while it sits at its
/// prompt.
private struct ShellPillAction: View {
    @ObservedObject var session: TerminalSession
    @EnvironmentObject private var store: TerminalStore

    var body: some View {
        if !session.isRunning {
            PillActionButton(symbol: "play.fill", tint: .green, help: "Start \(session.displayTitle)") {
                store.resumeIfPaused(session)
            }
        } else if session.hasForegroundJob {
            PillActionButton(symbol: "stop.fill", tint: .red, help: "Stop the running command (⌃C)") {
                session.interruptForegroundJob()
            }
        } else {
            Image(systemName: "terminal")
                .scaledFont(.system(size: 11))
                .foregroundStyle(Color.primary.opacity(0.85))
                .frame(width: 16, height: 16)
                .overlay(alignment: .bottomTrailing) {
                    RunningDot(isRunning: true).offset(x: 2, y: 1)
                }
        }
    }
}

/// The project's run configurations, one dropdown beside the terminals.
/// Like a JetBrains run selector, the pill shows the selected run, else
/// the one last started from the app (`ProjectNavigation.lastRun`), in
/// three parts: Run / Stop on the picked checkout, its status and name
/// (opens its terminal) and the chevron (opens the list). With no run
/// remembered it reads "Runs" and their count, and a click anywhere opens
/// the list. The popover lists every run on the picked checkout with
/// Run / Stop (right-click for `RunConfigMenuItems`) over New Run
/// Configuration….
struct RunsDropdown: View {
    @ObservedObject var root: RootProject
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var configStore: RunConfigStore
    @State private var open = false

    var body: some View {
        let entries = configStore.snapshot(forProjectPath: root.cwd)
            .filter { !root.isFavoriteTab(RootProject.runTabID($0.config.name)) }
        let selected = entries.first { $0.config.name == state.selectedRunConfigName }
        let current = selected ?? root.navigation.lastRun.flatMap { name in entries.first { $0.config.name == name } }
        let currentActions = current.map(actions(for:))
        RunSessionStatusObserver(run: currentActions?.run) { Group {
            if let current, let currentActions {
                SplitTabChrome(isSelected: selected != nil,
                               help: "\(current.config.name)\n\(current.config.command)",
                               onTap: { select(current.config.name) },
                               onChevron: { open.toggle() }) {
                    PillActionButton(symbol: currentActions.isLive ? "stop.fill" : "play.fill",
                                     tint: currentActions.isLive ? .red : .green,
                                     help: "\(currentActions.isLive ? "Stop" : "Run") \(current.config.name)") {
                        if currentActions.isLive { currentActions.stop() } else { currentActions.start() }
                    }
                } label: {
                    RunStatusDot(status: currentActions.run?.status ?? .idle)
                    Text(current.config.name)
                        .scaledFont(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                TabChrome(isSelected: false, onTap: { open.toggle() }) {
                    Image(systemName: "play")
                        .scaledFont(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                    DropdownTitle(title: "Runs", count: entries.count)
                    DropdownChevron()
                }
                .help("Run configurations")
            }
        } }
        .solidPopover(isPresented: $open, arrowEdge: .bottom) {
            DropdownList(isEmpty: entries.isEmpty, emptyText: "No run configurations", rowCount: entries.count) {
                ForEach(entries, id: \.ref.id) { entry in
                    let rowActions = actions(for: entry)
                    RunListRow(entry: entry, actions: rowActions, isSelected: entry.config.name == selected?.config.name) {
                        select(entry.config.name)
                        open = false
                    }
                    .contextMenu { RunConfigMenuItems(actions: rowActions, ref: entry.ref) }
                }
            } footer: {
                PickerActionRow("New Run Configuration\u{2026}") {
                    open = false
                    DispatchQueue.main.async { state.runConfigEditTarget = .new(projectPath: root.cwd) }
                }
            }
        }
    }

    /// Shows the run's terminal; picking it also makes it the pill's
    /// default, as picking a configuration does in JetBrains.
    private func select(_ name: String) {
        state.selectRunConfig(name)
        if root.navigation.lastRun != name {
            root.rememberRun(name)
            store.scheduleSave()
        }
    }

    private func actions(for entry: RunConfigEntry) -> RunConfigActions {
        RunConfigActions(config: entry.config, projectPath: root.cwd, checkout: state.runCheckout,
                         store: store, configStore: configStore, state: state)
    }
}

/// A dropdown pill split like a JetBrains run selector: three sibling
/// buttons on one tab chrome (`segmentHighlight`), so each is its own
/// click target (and its own Accessibility element): the action, the
/// item's label (opens it) and the chevron (opens the list).
private struct SplitTabChrome<Leading: View, Label: View>: View {
    let isSelected: Bool
    let help: String
    let onTap: () -> Void
    let onChevron: () -> Void
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let label: () -> Label
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 2) {
            leading()
            Button(action: onTap) {
                HStack(spacing: 6) { label() }
                    .padding(.horizontal, 3)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(help)
            DropdownChevronButton(action: onChevron)
        }
        .padding(.leading, 6)
        .padding(.trailing, 5)
        .frame(height: 28)
        .frame(maxWidth: 240)
        .segmentHighlight(isSelected: isSelected, hovering: hovering)
        .contentShape(Capsule())
        .onHover { hovering = $0 }
    }
}

/// A pill's own Run / Stop button.
private struct PillActionButton: View {
    let symbol: String
    let tint: Color
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .scaledFont(.system(size: 9))
                .foregroundStyle(tint)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// A pill's chevron as its own button: opens the list, while the rest of
/// the pill opens the item.
private struct DropdownChevronButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            DropdownChevron()
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Show all")
    }
}

/// A dropdown's popover: its rows (scrolling past ten or so), then its
/// New actions.
private struct DropdownList<Rows: View, Footer: View>: View {
    let isEmpty: Bool
    let emptyText: String
    let rowCount: Int
    @ViewBuilder let rows: () -> Rows
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isEmpty {
                Text(emptyText)
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                    .padding(12)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) { rows() }
                        .padding(6)
                }
                .frame(height: min(420, CGFloat(rowCount) * 40 + 12))
            }
            Divider()
            VStack(spacing: 0) { footer() }
                .padding(6)
        }
        .frame(width: 340)
    }
}

/// The selected session's name in a dropdown's label, live.
private struct SelectedSessionName: View {
    @ObservedObject var session: TerminalSession

    var body: some View {
        Text(session.displayTitle)
            .scaledFont(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.middle)
    }
}

private struct DropdownTitle: View {
    let title: String
    let count: Int

    var body: some View {
        Text(title)
            .scaledFont(.system(size: 12))
            .foregroundStyle(Color.primary.opacity(0.85))
        if count > 0 {
            Text("\(count)")
                .scaledFont(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.85))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
        }
    }
}

private struct DropdownChevron: View {
    var body: some View {
        Image(systemName: "chevron.down")
            .scaledFont(.system(size: 8, weight: .semibold))
            .foregroundStyle(Color.primary.opacity(0.85))
    }
}
