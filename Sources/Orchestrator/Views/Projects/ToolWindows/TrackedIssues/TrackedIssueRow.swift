import AppKit
import OrchestratorCore
import OrchestratorUI
import SwiftUI

extension TrackedIssueStatus {
    var tint: Color {
        switch self {
        case .new: return AppShellTokens.warningDot
        case .discussed: return Color.blue.asText
        case .inProgress: return Color.purple.asText
        case .done: return AppShellTokens.successDot
        }
    }

    var symbol: String {
        switch self {
        case .new: return "circle"
        case .discussed: return "bubble.left.and.bubble.right"
        case .inProgress: return "circle.lefthalf.filled"
        case .done: return "checkmark.circle.fill"
        }
    }
}

/// A status group's heading in the Issues panel.
struct TrackedIssueSectionHeader: View {
    let status: TrackedIssueStatus
    let count: Int

    var body: some View {
        HStack(spacing: AppShellTokens.paddingXS) {
            Text(status.label.uppercased())
                .scaledFont(.system(size: 10, weight: .semibold))
            Text("\(count)")
                .scaledFont(.system(size: 10).monospacedDigit())
        }
        .foregroundStyle(AppShellTokens.tertiaryInk)
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.top, AppShellTokens.paddingM)
        .padding(.bottom, AppShellTokens.paddingXS)
    }
}

/// One tracked issue: the status chip (a menu to change it), `#n`, the
/// title, where it is, and its detail and note (a click shows them in full).
struct TrackedIssueRow: View {
    let issue: TrackedIssue
    let isExpanded: Bool
    let onToggleExpanded: () -> Void
    let onStatus: (TrackedIssueStatus) -> Void
    let onCopy: () -> Void
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: AppShellTokens.paddingS) {
            statusMenu
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingXS) {
                    Text("#\(issue.number)")
                        .scaledFont(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(AppShellTokens.secondaryInk)
                    Text(issue.title)
                        .scaledFont(.system(size: 12, weight: .medium))
                        .strikethrough(issue.status == .done, color: AppShellTokens.tertiaryInk)
                        .foregroundStyle(issue.status == .done ? AppShellTokens.secondaryInk : Color.primary)
                        .lineLimit(isExpanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let location = issue.location {
                    Text(location)
                        .scaledFont(.system(size: 10, design: .monospaced))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                if let detail = issue.detail {
                    Text(detail)
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .lineLimit(isExpanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if let note = issue.note, isExpanded || issue.status != .new {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "text.bubble")
                            .scaledFont(.system(size: 9))
                        Text(note)
                            .lineLimit(isExpanded ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(issue.status.tint)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingS)
        .background(Color.primary.opacity(hovering ? 0.05 : 0), in: Rectangle())
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onToggleExpanded)
        .contextMenu {
            ForEach(TrackedIssueStatus.allCases, id: \.self) { status in
                Button { onStatus(status) } label: {
                    Label("Mark \(status.label)", systemImage: status.symbol)
                }
                .disabled(status == issue.status)
            }
            Divider()
            Button("Copy", action: onCopy)
            Divider()
            Button("Remove", role: .destructive, action: onRemove)
        }
        .help(isExpanded ? "Click to fold" : "Click to show it all")
    }

    private var statusMenu: some View {
        Menu {
            ForEach(TrackedIssueStatus.allCases, id: \.self) { status in
                Button { onStatus(status) } label: {
                    Label(status.label, systemImage: status.symbol)
                }
                .disabled(status == issue.status)
            }
        } label: {
            Image(systemName: issue.status.symbol)
                .scaledFont(.system(size: 12))
                .foregroundStyle(issue.status.tint)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        // A button-style menu with a plain button keeps the label's color;
        // `.borderlessButton` drew every status icon black.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("\(issue.status.label): click to change")
    }
}
