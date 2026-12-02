import Foundation
import OrchestratorPullRequests

/// What goes to GitHub, as one Markdown document: verdict, summary and the
/// included findings. "Copy as Markdown" and "Preview as GitHub shows it"
/// read it; the aside's counts come from `WillPost`.
enum ReviewMarkdown {
    /// The review's shape before posting, for the "Will post" aside.
    struct WillPost {
        var verdict: ReviewVerdict
        var summaryEdited: Bool
        var inline: [Finding]
        var general: [Finding]
        var keptLocal: [Finding]

        var keptLocalLabel: String {
            guard !keptLocal.isEmpty else { return "none" }
            let bySeverity = Dictionary(grouping: keptLocal, by: \.severity)
            return FindingSeverity.allCases.compactMap { s -> String? in
                guard let n = bySeverity[s]?.count else { return nil }
                return "\(n) \(s == .shouldFix ? "should fix" : s.label.lowercased())\(n == 1 || s == .shouldFix ? "" : "s")"
            }.joined(separator: ", ")
        }
    }

    /// `ownPullRequest`: the operator wrote the PR, so it posts as a comment.
    static func willPost(review: ReviewRecord, findings: [Finding], changedPaths: Set<String>, ownPullRequest: Bool = false) -> WillPost {
        let included = findings.filter(\.included)
        return WillPost(
            verdict: review.effectiveVerdict.postable(ownPullRequest: ownPullRequest),
            summaryEdited: review.editedSummary != nil,
            inline: included.filter { !PullRequestFormatting.isGeneralComment($0, changedPaths: changedPaths) },
            general: included.filter { PullRequestFormatting.isGeneralComment($0, changedPaths: changedPaths) },
            keptLocal: findings.filter { !$0.included })
    }

    static func render(review: ReviewRecord, findings: [Finding], changedPaths: Set<String>, ownPullRequest: Bool = false) -> String {
        let plan = willPost(review: review, findings: findings, changedPaths: changedPaths, ownPullRequest: ownPullRequest)
        var out: [String] = []
        out.append("## Review of #\(review.number) · \(plan.verdict.label)")
        out.append("")
        // Before posting, only the operator's own summary: the written one
        // does not exist until the review is posted.
        let unwritten = review.status != .posted && review.editedSummary == nil
        let summary = unwritten ? "" : review.postedSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if unwritten && !(plan.inline.isEmpty && plan.general.isEmpty) {
            out.append("_The summary comment is written from these comments when the review is posted._")
            out.append("")
        } else if !summary.isEmpty {
            out.append(summary)
            out.append("")
        }
        if !plan.inline.isEmpty {
            out.append("### Inline comments")
            out.append("")
            for f in plan.inline.sorted(by: order) {
                out.append("- **\(f.severity.label)** · `\(f.location ?? "")` — \(f.title)")
                out.append("")
                out.append(indent(f.postedBody))
                out.append("")
            }
        }
        if !plan.general.isEmpty {
            out.append("### General comments")
            out.append("")
            for f in plan.general.sorted(by: order) {
                let location = f.location.map { " · `\($0)`" } ?? ""
                out.append("- **\(f.severity.label)**\(location) — \(f.title)")
                out.append("")
                out.append(indent(f.postedBody))
                out.append("")
            }
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private static func order(_ a: Finding, _ b: Finding) -> Bool {
        let sa = FindingSeverity.allCases.firstIndex(of: a.severity) ?? 0
        let sb = FindingSeverity.allCases.firstIndex(of: b.severity) ?? 0
        if sa != sb { return sa < sb }
        if a.path != b.path { return (a.path ?? "") < (b.path ?? "") }
        return (a.line ?? 0) < (b.line ?? 0)
    }

    private static func indent(_ text: String) -> String {
        text.components(separatedBy: "\n").map { "  " + $0 }.joined(separator: "\n")
    }
}
