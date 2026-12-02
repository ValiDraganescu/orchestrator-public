import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// The project's plain terminals, one dropdown at the end of the session
/// tabs. It reads "Terminals" and their count, or the selected terminal's
/// name (selected like a tab). The popover lists every terminal (click to
/// open, right-click for `ShellSessionMenuItems`, rename in place) over
/// Shell here and a native terminal window.
struct TerminalsDropdown: View {
    @ObservedObject var root: RootProject
    let actions: ProjectSpawnActions
    @EnvironmentObject private var state: AppState
    @State private var open = false

    var body: some View {
        // Favorites are tabs beside the agents, not rows here.
        let shells = SessionTabs.shells(in: root.children).filter { !root.isFavoriteTab($0.id.uuidString) }
        let selected = shells.first { $0.id == state.selectedSessionID }
        TabChrome(isSelected: selected != nil, onTap: { open.toggle() }) {
            Image(systemName: "terminal")
                .scaledFont(.system(size: 11))
                .foregroundStyle(Color.primary.opacity(0.85))
            if let selected {
                SelectedSessionName(session: selected)
                RunningDot(isRunning: selected.isRunning)
            } else {
                DropdownTitle(title: "Terminals", count: shells.count)
            }
            DropdownChevron()
        }
        .help("Terminals")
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

/// The project's run configurations, one dropdown beside the terminals.
/// It reads "Runs" and their count, or the selected run's status and name.
/// The popover lists every run on the picked checkout with Run / Stop
/// (right-click for `RunConfigMenuItems`) over New Run Configuration….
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
        let selectedActions = selected.map(actions(for:))
        RunSessionStatusObserver(run: selectedActions?.run) {
            TabChrome(isSelected: selected != nil, onTap: { open.toggle() }) {
                if let selected, let selectedActions {
                    RunStatusDot(status: selectedActions.run?.status ?? .idle)
                    Text(selected.config.name)
                        .scaledFont(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                } else {
                    Image(systemName: "play")
                        .scaledFont(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                    DropdownTitle(title: "Runs", count: entries.count)
                }
                DropdownChevron()
            }
        }
        .help("Run configurations")
        .solidPopover(isPresented: $open, arrowEdge: .bottom) {
            DropdownList(isEmpty: entries.isEmpty, emptyText: "No run configurations", rowCount: entries.count) {
                ForEach(entries, id: \.ref.id) { entry in
                    let rowActions = actions(for: entry)
                    RunListRow(entry: entry, actions: rowActions, isSelected: entry.config.name == selected?.config.name) {
                        state.selectRunConfig(entry.config.name)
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

    private func actions(for entry: RunConfigEntry) -> RunConfigActions {
        RunConfigActions(config: entry.config, projectPath: root.cwd, checkout: state.runCheckout,
                         store: store, configStore: configStore, state: state)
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
