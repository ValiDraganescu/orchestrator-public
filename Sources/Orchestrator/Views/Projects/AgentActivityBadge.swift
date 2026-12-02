import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// Trailing Team-row glyph for what the agent is doing: a pulsing orange
/// alert while it waits on the user, a check once it finished its turn,
/// a spinner while it works, an hourglass while its turn is over but
/// work it started still runs in the background. Nothing for a fresh /
/// unknown agent.
///
/// The looping glyphs are `CASymbol`s or the native spinner, never `.symbolEffect(.repeating)`:
/// a SwiftUI repeating effect re-renders on the main thread every frame
/// and was the main cause of terminal input lag while agents worked.
struct AgentActivityBadge: View {
    let activity: AgentActivity
    let since: Date?
    let onSelectedRow: Bool
    @Environment(\.textScale) private var textScale

    var body: some View {
        switch activity {
        case .needsInput(let reason):
            CASymbol(systemName: "exclamationmark.bubble.fill", pointSize: 12, weight: .semibold,
                     color: onSelectedRow ? .white : .systemOrange, motion: .pulse)
                .help(tooltip(reason))
        case .finished:
            Image(systemName: "checkmark.circle.fill")
                .scaledFont(.system(size: 11))
                .foregroundStyle(onSelectedRow ? Color.white.opacity(0.9) : Color.green.opacity(0.85))
                .help(tooltip("Finished, idle"))
        case .working:
            // The native AppKit spinner animates in Core Animation, so it
            // costs the main thread nothing per frame.
            ProgressView()
                .controlSize(textScale < 1.25 ? .mini : textScale < 1.6 ? .small : .regular)
                .frame(width: 12 * textScale, height: 12 * textScale)
                .help("Working")
        case .background(let tasks):
            // Turn ended, but its background work (tests, a build, a
            // subagent) is still running — in progress, not done.
            HStack(spacing: 2) {
                CASymbol(systemName: "hourglass", pointSize: 10, weight: .semibold,
                         color: onSelectedRow ? NSColor.white.withAlphaComponent(0.85) : .secondaryLabelColor, motion: .pulse)
                if tasks.count > 1 {
                    Text("\(tasks.count)").scaledFont(.system(size: 9, weight: .semibold))
                }
            }
            .foregroundStyle(onSelectedRow ? Color.white.opacity(0.85) : Color.secondary)
            .help(tooltip(backgroundHelp(tasks)))
        case .none:
            EmptyView()
        }
    }

    private func backgroundHelp(_ tasks: [String]) -> String {
        let noun = tasks.count == 1 ? "background task" : "\(tasks.count) background tasks"
        return "Working: waiting on \(noun)\n" + tasks.map { "• " + $0 }.joined(separator: "\n")
    }

    private func tooltip(_ text: String) -> String {
        guard let since else { return text }
        let rel = RelativeDateTimeFormatter().localizedString(for: since, relativeTo: Date())
        return "\(text) (\(rel))"
    }
}
