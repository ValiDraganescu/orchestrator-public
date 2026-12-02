import Foundation
import OrchestratorCore

/// Writes the review's summary comment when it is posted, from the
/// findings going out with it: what the review asks the author to change,
/// never what the PR does (the author knows). One `claude -p --model
/// sonnet` run through `ClaudePrint` (empty scratch directory, no tools,
/// no MCP, no session). When `claude` is missing or the run fails, the
/// summary is `fallback`: the same asks as a plain list.
public enum ReviewSummaryWriter {
    static let timeout: TimeInterval = 90

    static let instructions = """
    You write the summary comment of a GitHub pull request review, posted under the reviewer's name above the \
    review's comments. The author already knows what their pull request does: never describe, restate or praise \
    the change. Summarise only what the review asks the author to change, from the verdict and the review comments \
    the user sends.
    Shape: one short opening sentence that says what the verdict asks (for example "Two things need to change \
    before this can merge."), then a markdown bullet list with one bullet per requested change, blocking ones \
    first, then should-fix ones. Comments that ask for the same thing share one bullet. Name the file in \
    backticks when the comment has one. Nits get no bullets of their own: end with one line such as \
    "Plus three small nits inline." when there are any.
    Plain and direct, written to the author. No headings, no greeting, no sign-off, no mention of tools or AI. \
    Reply with ONLY the comment.
    If there are no comments, reply with exactly: none
    """

    public static let arguments = [
        "-p",
        "--model", "sonnet",
        "--tools", "",
        "--no-session-persistence",
        "--strict-mcp-config",
        "--disable-slash-commands",
        "--output-format", "text",
        "--system-prompt", instructions,
    ]

    /// What the model sees: the verdict and every included finding.
    static func input(verdict: ReviewVerdict, findings: [Finding]) -> String {
        var lines = ["Verdict: \(verdict.rawValue)", "", "Review comments:"]
        for (i, f) in findings.enumerated() {
            let location = f.location.map { " (\($0))" } ?? ""
            lines.append("\(i + 1). [\(f.severity.label)] \(f.title)\(location)")
            for line in f.postedBody.split(separator: "\n", omittingEmptySubsequences: false) {
                lines.append("   \(line)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// The summary for these included findings. Empty when there are
    /// none (an approve with nothing to ask posts no body).
    public static func write(verdict: ReviewVerdict, findings: [Finding]) async -> String {
        guard !findings.isEmpty else { return "" }
        if let reply = await ClaudePrint.run(arguments: arguments, input: input(verdict: verdict, findings: findings),
                                             timeout: timeout, label: "ReviewSummaryWriter"),
           let summary = parse(reply) {
            return summary
        }
        return fallback(verdict: verdict, findings: findings)
    }

    /// The reply tidied; nil for "none" or an empty reply.
    static func parse(_ reply: String) -> String? {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.lowercased() != "none" else { return nil }
        return text
    }

    /// The asks without a model: an opening line for the verdict, a bullet
    /// per blocking / should-fix finding, the nits counted.
    static func fallback(verdict: ReviewVerdict, findings: [Finding]) -> String {
        guard !findings.isEmpty else { return "" }
        let asks = findings.filter { $0.severity != .nit }
        let nits = findings.count - asks.count
        var lines: [String] = []
        switch verdict {
        case .requestChanges: lines.append("Please address the following before this can merge:")
        case .comment: lines.append("A few things to look at:")
        case .approve: lines.append("Approved, with a few things worth a follow-up:")
        }
        for f in asks.sorted(by: { ($0.severity == .blocking ? 0 : 1) < ($1.severity == .blocking ? 0 : 1) }) {
            let location = f.path.map { " in `\($0)`" } ?? ""
            lines.append("- **\(f.severity.label)**\(location): \(f.title)")
        }
        if nits > 0 {
            let count = nits == 1 ? "one small nit" : "\(nits) small nits"
            if asks.isEmpty { lines.append("Only \(count), see the inline comments.") }
            else { lines.append("Plus \(count) inline.") }
        }
        return lines.joined(separator: "\n")
    }
}
