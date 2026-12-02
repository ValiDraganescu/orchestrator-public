import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// The agents of one checkout, under its row in the worktree picker's
/// popover: one compact line each (engine mark, title, model / effort
/// chips, activity). Nothing at all for a checkout with no agent, so it
/// adds no height. Lines start under the row's name, past its swatch.
struct WorktreeAgentLines: View {
    let agents: [TerminalSession]
    let selectedID: TerminalSession.ID?
    let onPick: (TerminalSession) -> Void

    /// Row padding + swatch + spacing in `WorktreeChoiceLabel`.
    static let leadingInset: CGFloat = AppShellTokens.paddingM + 20 + AppShellTokens.paddingS

    var body: some View {
        if !agents.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(agents, id: \.id) { agent in
                    WorktreeAgentLine(session: agent, isSelected: agent.id == selectedID) { onPick(agent) }
                }
            }
            .padding(.leading, Self.leadingInset - AppShellTokens.paddingS)
            .padding(.bottom, 2)
        }
    }
}

/// One agent: mark, title, model / effort, activity. Click opens it (its
/// checkout picked too).
private struct WorktreeAgentLine: View {
    @ObservedObject var session: TerminalSession
    let isSelected: Bool
    let onTap: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: AppShellTokens.paddingS) {
                AgentEngineLogo(session.engine.mark, size: 11)
                    .opacity(session.isRunning ? 1 : 0.5)
                Text(session.displayTitle)
                    .scaledFont(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(session.isRunning ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                Spacer(minLength: AppShellTokens.paddingXS)
                ModelEffortChips(session: session)
                activity.frame(minWidth: 12)
            }
            .padding(.horizontal, AppShellTokens.paddingS)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall, style: .continuous)
                    .fill(Color.primary.opacity(isSelected ? 0.09 : hovering ? 0.06 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(session.engine.label) · \(session.isRunning ? "running" : "paused")\n"
            + AgentModelEffortLabel.help(model: session.model, effort: session.effort,
                                         agentFile: session.agent, engine: session.engine))
    }

    @ViewBuilder private var activity: some View {
        if session.isRunning, session.activity != .none {
            AgentActivityBadge(activity: session.activity, since: session.activitySince, onSelectedRow: false)
                .allowsHitTesting(false)
        } else if !session.isRunning {
            Image(systemName: "pause.circle")
                .scaledFont(.system(size: 10))
                .foregroundStyle(AppShellTokens.tertiaryInk)
                .help("Paused: opens on a fresh start")
        } else {
            RunningDot(isRunning: true)
        }
    }
}

/// The model then the effort as small capsules; an unset one reads a
/// quiet "default" (`AgentModelEffortLabel.parts`).
private struct ModelEffortChips: View {
    @ObservedObject var session: TerminalSession

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(AgentModelEffortLabel.parts(model: session.model, effort: session.effort).enumerated()),
                    id: \.offset) { _, part in
                Text(part.text)
                    .scaledFont(.system(size: 9, weight: part.isDefault ? .regular : .medium, design: .monospaced))
                    .foregroundStyle(part.isDefault ? .tertiary : .secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.primary.opacity(part.isDefault ? 0.04 : 0.08)))
            }
        }
    }
}
