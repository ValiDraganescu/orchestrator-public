import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// A favorite plain terminal's tab beside the agents (`RootProject.favoriteTabs`):
/// its name (renamed in place), running dot, and the dropdown's right-click.
struct FavoriteShellTab: View {
    @ObservedObject var session: TerminalSession
    let isSelected: Bool
    let actions: ProjectSpawnActions
    @EnvironmentObject private var state: AppState

    var body: some View {
        TabChrome(isSelected: isSelected, onTap: { state.selectTerminalSession(session.id) }) {
            Image(systemName: "terminal")
                .scaledFont(.system(size: 11))
                .foregroundStyle(Color.primary.opacity(0.85))
                .frame(width: 14)
            SessionTabTitle(session: session, isSelected: isSelected)
            RunningDot(isRunning: session.isRunning)
        }
        .help(session.cwd.map { "\(session.displayTitle)\n\($0)" } ?? session.displayTitle)
        .contextMenu { ShellSessionMenuItems(session: session, actions: actions) }
    }
}

/// A favorite run configuration's tab beside the agents: its status on the
/// picked checkout and name, with Run / Stop and the rest on right-click.
struct FavoriteRunTab: View {
    let entry: RunConfigEntry
    let actions: RunConfigActions
    let isSelected: Bool
    @EnvironmentObject private var state: AppState

    var body: some View {
        RunSessionStatusObserver(run: actions.run) {
            TabChrome(isSelected: isSelected, onTap: { state.selectRunConfig(entry.config.name) }) {
                RunStatusDot(status: actions.run?.status ?? .idle)
                Text(entry.config.name)
                    .scaledFont(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(Color.primary.opacity(isSelected ? 1 : 0.85))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button {
                    if actions.isLive { actions.stop() } else { actions.start() }
                } label: {
                    Image(systemName: actions.isLive ? "stop.fill" : "play.fill")
                        .scaledFont(.system(size: 8))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(actions.isLive ? "Stop" : "Run")
            }
        }
        .help("\(entry.config.name)\n\(entry.config.command)")
        .contextMenu { RunConfigMenuItems(actions: actions, ref: entry.ref) }
    }
}
