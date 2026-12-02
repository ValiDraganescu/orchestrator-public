import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// Colours of the Issues page: a severity, a state, a tag.
enum IssuesStyle {
    static func color(severity: String) -> Color {
        switch severity.lowercased() {
        case "major": return .red
        case "minor": return .orange
        case "question": return .blue
        default: return .secondary
        }
    }

    static func color(state: String) -> Color {
        switch state.lowercased() {
        case "in progress": return .blue
        case "in review": return .purple
        case "done": return .green
        case "blocked": return .red
        default: return .secondary
        }
    }

    /// A severity tag in its severity's colour, a flag in blue; nil for every other tag.
    static func tint(tag: String) -> Color? {
        if tag.hasPrefix("severity:") { return color(severity: String(tag.dropFirst(9))) }
        return tag.contains(":") ? nil : .blue
    }
}

/// Every tag in use, grouped, each with its count. A click switches a tag; within a group the
/// picked tags combine with OR, across groups with AND.
struct IssuesFilterBar: View {
    let groups: [IssuesListing.Group]
    let toggle: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            ForEach(groups) { group in
                HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingS) {
                    Text(group.label)
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .frame(width: 58, alignment: .leading)
                    FlowRow(spacing: 5) {
                        ForEach(group.tags) { tag in
                            IssueTagToggle(tag: tag) { toggle(tag.tag) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, IssueColumn.inset)
        .padding(.vertical, AppShellTokens.paddingM)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct IssueTagToggle: View {
    let tag: IssuesListing.Tag
    let action: () -> Void

    var body: some View {
        let tint = IssuesStyle.tint(tag: tag.tag)
        Button(action: action) {
            HStack(spacing: 4) {
                Text(tag.value)
                    .scaledFont(.system(size: 11, weight: tag.isOn ? .semibold : .regular))
                Text("\(tag.count)")
                    .scaledFont(.system(size: 10))
                    .monospacedDigit()
                    .opacity(0.75)
            }
            .lineLimit(1)
            .foregroundStyle(tag.isOn ? Color.white : (tint?.asText ?? Color.primary))
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(tag.isOn ? Color.accentColor : (tint?.opacity(0.16) ?? Color.primary.opacity(0.07)), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(tag.isOn ? "Showing \(tag.tag). Click to stop filtering by it." : "Show only \(tag.tag)")
        .accessibilityAddTraits(tag.isOn ? .isSelected : [])
    }
}

/// A row's tags as small chips on one line; the severity is left to its own column. The tags that
/// don't fit the column are counted in a "+N" (all of them are in the tooltip), so a row never wraps
/// onto a second line (`IssueRowView`).
struct IssueTagChips: View {
    let tags: [String]

    /// The tags shown: every one but the severity.
    static func shown(_ tags: [String]) -> [String] {
        tags.filter { !$0.hasPrefix("severity:") }
    }

    var body: some View {
        let shown = Self.shown(tags)
        // The longest prefix that fits, the rest counted; the last choice (just "+N") always shows.
        ViewThatFits(in: .horizontal) {
            ForEach(Array(stride(from: shown.count, through: 0, by: -1)), id: \.self) { kept in
                line(shown, keeping: kept)
            }
        }
        .help(shown.joined(separator: "  "))
    }

    private func line(_ shown: [String], keeping kept: Int) -> some View {
        HStack(spacing: 4) {
            ForEach(shown.prefix(kept), id: \.self) { tag in
                Chip(label: tag.firstIndex(of: ":").map { String(tag[tag.index(after: $0)...]) } ?? tag,
                     color: IssuesStyle.tint(tag: tag) ?? .secondary, size: .compact)
                    .fixedSize()
            }
            if kept < shown.count {
                Text("+\(shown.count - kept)")
                    .scaledFont(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize()
            }
        }
    }
}
