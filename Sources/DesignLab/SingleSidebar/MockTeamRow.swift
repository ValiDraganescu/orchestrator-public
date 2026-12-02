import SwiftUI
import OrchestratorUI

/// Static copy of the app's `TeamRowView` look (presence dot, worktree
/// tint wash + stripe, indented members on a guide line, activity badge,
/// unread pill, run dot) so the prototype reads like the real sidebar.
struct MockTeamRow: View {
    let agent: MockAgent
    let isSelected: Bool
    var depth: Int = 0
    var tint: Color? = nil
    var branch: String? = nil
    let onTap: () -> Void

    private var indent: CGFloat { CGFloat(depth) * 18 }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: AppShellTokens.paddingM) {
                Circle()
                    .fill(agent.running ? Color.green : Color.gray.opacity(0.5))
                    .frame(width: 7, height: 7)
                Image(systemName: depth > 0 ? "arrow.turn.down.right" : "sparkle")
                    .font(.system(size: depth > 0 ? 10 : 11, weight: depth > 0 ? .medium : .regular))
                    .frame(width: 14)
                    .foregroundStyle(isSelected ? .white : (tint ?? .secondary))
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.name)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .white : .primary)
                        .lineLimit(1)
                    if let branch {
                        Text(branch)
                            .font(.system(size: 10))
                            .foregroundStyle(isSelected ? Color.white.opacity(0.8) : .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer()
                if let forked = agent.forkedFrom {
                    Chip(label: "from \(forked)", color: .secondary, size: .compact)
                }
                if agent.running {
                    MockActivityBadge(activity: agent.activity, onSelectedRow: isSelected)
                }
                if agent.unread > 0 {
                    UnreadPill(count: agent.unread)
                }
                Circle()
                    .fill(agent.running ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 6, height: 6)
            }
            .padding(.leading, 10 + indent)
            .padding(.trailing, 10)
            .padding(.vertical, AppShellTokens.paddingXS)
            .background(rowBackground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var rowBackground: some View {
        let shape = RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
        return ZStack(alignment: .leading) {
            if depth > 0, let tint {
                Rectangle()
                    .fill(tint.opacity(0.55))
                    .frame(width: 2)
                    .padding(.leading, 13)
            }
            Group {
                if isSelected {
                    shape.fill(Color.accentColor)
                } else if let tint {
                    shape.fill(tint.opacity(0.12))
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(tint)
                                .frame(width: 3)
                                .padding(.vertical, 4)
                                .padding(.leading, 2)
                        }
                } else {
                    shape.fill(Color.clear)
                }
            }
            .padding(.leading, indent)
        }
        .padding(.horizontal, 4)
    }
}

/// Blue unread-message count.
struct UnreadPill: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text("\(count)")
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.accentColor))
                .foregroundStyle(.white)
        }
    }
}

/// Same glyphs as the app's `AgentActivityBadge`.
struct MockActivityBadge: View {
    let activity: MockActivity
    var onSelectedRow = false

    var body: some View {
        switch activity {
        case .none:
            EmptyView()
        case .working:
            Image(systemName: "ellipsis")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(onSelectedRow ? Color.white.opacity(0.8) : .secondary)
                .symbolEffect(.variableColor.iterative, options: .repeating)
                .help("Working")
        case .finished:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(onSelectedRow ? .white : .green)
                .help("Finished — idle")
        case .needsInput(let reason):
            Image(systemName: "exclamationmark.bubble.fill")
                .font(.system(size: 11))
                .foregroundStyle(onSelectedRow ? .white : .orange)
                .symbolEffect(.pulse, options: .repeating)
                .help(reason)
        }
    }
}
