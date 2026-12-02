import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPullRequests

/// Labels, colors and small chips the Pull Requests views share.
enum PullRequestFormatting {
    /// "2h", "1d", "3w" — the list's Age column.
    static func age(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h" }
        if seconds < 7 * 86_400 { return "\(Int(seconds / 86_400))d" }
        if seconds < 30 * 86_400 { return "\(Int(seconds / (7 * 86_400)))w" }
        return "\(Int(seconds / (30 * 86_400)))mo"
    }

    /// "Refreshed 40s ago".
    static func refreshed(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "Not refreshed yet" }
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 5 { return "Refreshed just now" }
        if seconds < 60 { return "Refreshed \(Int(seconds))s ago" }
        if seconds < 3600 { return "Refreshed \(Int(seconds / 60))m ago" }
        return "Refreshed \(Int(seconds / 3600))h ago"
    }

    static func shortSHA(_ sha: String) -> String { String(sha.prefix(7)) }

    static func duration(_ seconds: Int?) -> String {
        guard let seconds else { return "" }
        if seconds < 60 { return "\(seconds)s" }
        return "\(seconds / 60)m \(seconds % 60)s"
    }

    /// "4m 12s", "1h 03m" — how long a first pass took / has been running.
    static func elapsed(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        if seconds < 3600 { return duration(seconds) }
        return "\(seconds / 3600)h \(String(format: "%02d", (seconds % 3600) / 60))m"
    }

    /// GitHub-style past-tense verdict: "changes requested".
    static func postedVerdict(_ verdict: ReviewVerdict) -> String {
        switch verdict {
        case .approve: return "approved"
        case .comment: return "commented"
        case .requestChanges: return "changes requested"
        }
    }

    static func verdictColor(_ verdict: ReviewVerdict) -> Color {
        switch verdict {
        case .approve: return GitColors.added
        case .comment: return .secondary
        case .requestChanges: return GitColors.deleted
        }
    }

    static func severityColor(_ severity: FindingSeverity) -> Color {
        switch severity {
        case .blocking: return GitColors.deleted
        case .shouldFix: return GitColors.modified
        case .nit: return .secondary
        }
    }

    static func severityLabel(_ severity: FindingSeverity) -> String {
        severity.label.lowercased()
    }

    /// Whether a finding posts as an inline comment (anchored to a line
    /// GitHub knows) or as a general comment.
    static func isGeneralComment(_ finding: Finding, changedPaths: Set<String>) -> Bool {
        guard let path = finding.path, finding.line != nil else { return true }
        return !changedPaths.contains(path)
    }
}

/// The CI roll-up as the list shows it: "✓ 4 / 4", "● 2 / 4 running", "✗ 1 / 4".
struct CheckRollupChip: View {
    let rollup: CheckRollup
    var size: ChipSize = .regular

    var body: some View {
        switch rollup {
        case .none:
            Chip(label: "no checks", color: .secondary, size: size)
        case .passing(let total):
            Chip(label: "\(total) / \(total)", color: GitColors.added, icon: "checkmark", size: size)
        case .pending(let done, let total):
            Chip(label: "\(done) / \(total) running", color: GitColors.modified, icon: "circle.fill", size: size)
        case .failing(let failed, let total):
            Chip(label: "\(failed) / \(total) failing", color: GitColors.deleted, icon: "xmark", size: size)
        }
    }
}

/// One check's status glyph in the detail pane.
struct CheckStatusGlyph: View {
    let status: CheckStatus

    var body: some View {
        switch status {
        case .success:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(GitColors.added)
        case .failure:
            Image(systemName: "xmark.circle.fill").foregroundStyle(GitColors.deleted)
        case .pending:
            Image(systemName: "circle.dotted").foregroundStyle(GitColors.modified)
        case .skipped:
            Image(systemName: "minus.circle").foregroundStyle(AppShellTokens.secondaryInk)
        case .cancelled:
            Image(systemName: "slash.circle").foregroundStyle(AppShellTokens.secondaryInk)
        }
    }
}

/// The Review column's pill: none / in review · N findings / posted ·
/// verdict / detached.
struct ReviewStatePill: View {
    let review: ReviewRecord?
    let findingCount: Int
    var size: ChipSize = .regular
    /// On the list's selected (accent-filled) row the tinted fill is
    /// unreadable: render as a white outline instead.
    var onAccent: Bool = false

    var body: some View {
        if let review {
            switch review.status {
            case .starting:
                chip("starting…", .blue)
            case .active:
                chip("in review · \(findingCount) finding\(findingCount == 1 ? "" : "s")", .blue)
            case .detached:
                chip("detached · \(findingCount) finding\(findingCount == 1 ? "" : "s")", GitColors.modified)
            case .posted:
                chip("posted · \(PullRequestFormatting.postedVerdict(review.effectiveVerdict))", GitColors.added)
            case .discarded:
                chip("discarded", .secondary)
            }
        } else {
            chip("none", .secondary)
        }
    }

    private func chip(_ label: String, _ color: Color) -> some View {
        Chip(label: label, color: onAccent ? .white : color, style: onAccent ? .outlined : .filled, size: size)
    }
}

/// The workspace header's status, counted from `firstPassStartedAt` (set by
/// the store on start, start-again, Re-run and a re-armed resume):
/// "first pass done · 4m 12s" once the
/// reviewer's report is in (`firstPassFinishedAt`), "reviewing · 1m 03s"
/// ticking while it is still working and the session is live, otherwise
/// the plain `ReviewStatePill`. Ticks once a second through
/// `TimelineView` (no SwiftUI animation loop) and only while live.
struct ReviewClockPill: View {
    let review: ReviewRecord
    let findingCount: Int
    let session: TerminalSession?

    var body: some View {
        if let finished = review.firstPassFinishedAt, review.status == .active {
            Chip(label: "first pass done · \(PullRequestFormatting.elapsed(from: review.firstPassStartedAt, to: finished))",
                 color: GitColors.added, size: .compact)
        } else if let session, review.status == .active || review.status == .starting {
            ReviewingClock(session: session, since: review.firstPassStartedAt, fallback: review, findingCount: findingCount)
        } else {
            ReviewStatePill(review: review, findingCount: findingCount, size: .compact)
        }
    }
}

/// Observes the session so the clock stops the moment it is no longer live.
private struct ReviewingClock: View {
    @ObservedObject var session: TerminalSession
    let since: Date
    let fallback: ReviewRecord
    let findingCount: Int

    var body: some View {
        if session.isRunning {
            TimelineView(.periodic(from: since, by: 1)) { context in
                Chip(label: "reviewing · \(PullRequestFormatting.elapsed(from: since, to: context.date))", color: .blue, size: .compact)
                    .monospacedDigit()
            }
        } else {
            ReviewStatePill(review: fallback, findingCount: findingCount, size: .compact)
        }
    }
}

/// Dismissible error line over the content: every store failure lands
/// here instead of crashing or disappearing.
struct PullRequestErrorBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(GitColors.modified)
            Text(message)
                .scaledFont(.system(size: 11))
                .lineLimit(2)
                .textSelection(.enabled)
            Spacer()
            IconButton(symbol: "xmark", help: "Dismiss", size: 10, action: dismiss)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingS)
        .background(GitColors.modified.opacity(0.12))
    }
}

/// Small monospace secondary text ("#198", "feat/x → main").
struct MonoText: View {
    let text: String
    var size: CGFloat = 11
    var color: Color = .secondary

    init(_ text: String, size: CGFloat = 11, color: Color = .secondary) {
        self.text = text
        self.size = size
        self.color = color
    }

    var body: some View {
        Text(text)
            .scaledFont(.system(size: size, design: .monospaced))
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

/// Uppercase section label, as the design's `.sec`.
struct SectionLabel: View {
    let text: String
    var color: Color = .secondary

    init(_ text: String, color: Color = .secondary) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text.uppercased())
            .scaledFont(.system(size: 10, weight: .bold))
            .tracking(0.6)
            .foregroundStyle(color)
    }
}
