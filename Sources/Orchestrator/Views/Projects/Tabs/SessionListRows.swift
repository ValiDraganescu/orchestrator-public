import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// A session in a popover list (the "+" menu, the Terminals dropdown): its
/// mark, name (renamed in place on `SessionRename.begin`), where it runs,
/// and whether it's running.
struct SessionListRow: View {
    @ObservedObject var session: TerminalSession
    let isAgent: Bool
    var isSelected = false
    let onTap: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: AppShellTokens.paddingM) {
                if isAgent {
                    AgentEngineLogo(session.engine.mark, size: 13).frame(width: 16)
                } else {
                    Image(systemName: "terminal")
                        .scaledFont(.system(size: 12))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .frame(width: 16)
                }
                VStack(alignment: .leading, spacing: 1) {
                    SessionTabTitle(session: session, isSelected: true)
                    Text(subtitle)
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if isAgent, session.isRunning {
                    AgentActivityBadge(activity: session.activity, since: session.activitySince, onSelectedRow: false)
                }
                RunningDot(isRunning: session.isRunning)
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                    .fill(Color.primary.opacity(isSelected ? 0.11 : hovering ? 0.07 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private var subtitle: String {
        if isAgent {
            return [session.engine.shortLabel, session.worktreeBranch ?? "main checkout"].joined(separator: " · ")
        }
        guard let cwd = session.cwd else { return "" }
        let home = NSHomeDirectory()
        return cwd.hasPrefix(home) ? "~" + cwd.dropFirst(home.count) : cwd
    }
}

/// A run configuration in a popover list: status, name, command, and a
/// Run / Stop button.
struct RunListRow: View {
    let entry: RunConfigEntry
    let actions: RunConfigActions
    var isSelected = false
    let onTap: () -> Void
    @State private var hovering = false

    var body: some View {
        RunSessionStatusObserver(run: actions.run) {
            HStack(spacing: AppShellTokens.paddingM) {
                Button(action: onTap) {
                    HStack(spacing: AppShellTokens.paddingM) {
                        RunStatusDot(status: actions.run?.status ?? .idle)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.config.name)
                                .scaledFont(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                            Text(entry.config.command)
                                .scaledFont(.system(size: 10, design: .monospaced))
                                .foregroundStyle(AppShellTokens.secondaryInk)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button(actions.isLive ? "Stop" : "Run") {
                    if actions.isLive { actions.stop() } else { actions.start() }
                }
                .controlSize(.small)
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                    .fill(Color.primary.opacity(isSelected ? 0.11 : hovering ? 0.07 : 0))
            )
            .onHover { hovering = $0 }
        }
    }
}
