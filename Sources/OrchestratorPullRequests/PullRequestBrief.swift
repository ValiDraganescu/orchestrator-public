import Foundation
import OrchestratorCore

// The reviewer's per-PR facts and the app's contract with it. HOW to review
// is the `pr_review_instructions` tool (`ReviewInstructions`: the operator's
// shared text plus the project's extra, read fresh on every call, edited in
// Settings → Pull Requests); the brief asks the reviewer to call it.
// What stays here is what the app depends on: the PR, the worktree, the
// pinned diff, the tools, the report address and the `VERDICT:` line
// `PullRequestReport.parse` reads, and the worktree rules: run and edit
// freely, commit only proof tests, never push or write to GitHub (here, not
// only in the instructions: the operator's edited copy may predate them). `startReview`
// types it as the first prompt; "Re-run first pass" types it again.

public enum PullRequestBrief {
    public static func firstPass(review: ReviewRecord, detail: PullRequestDetail, address: String) -> String {
        let s = detail.summary
        let worktree = review.worktreePath ?? "(worktree)"
        let checks = detail.checks.isEmpty
            ? "no CI checks reported"
            : detail.checks.map { "\($0.name): \($0.status.rawValue)" }.joined(separator: ", ")
        let files = detail.files.count
        let base: String
        let diffHint: String
        if let pinned = review.baseSHA, !pinned.isEmpty {
            base = "\(s.baseRef) at \(pinned.prefix(12))"
            diffHint = "The change under review is `git diff \(pinned)...\(review.headSHA)` (the base commit is pinned; `origin/\(s.baseRef)` only says where it merges and may have moved on, merged this PR or be gone)."
        } else {
            base = s.baseRef
            diffHint = "The base branch is available as `origin/\(s.baseRef)`; `git diff origin/\(s.baseRef)...\(review.headSHA)` is the change under review."
        }
        return """
        PR REVIEW — \(review.remote.slug) #\(review.number): \(s.title)
        Author: \(s.author). Base: \(base). Head: \(review.headSHA.prefix(12)) (\(s.headRef)). \(s.additions) additions, \(s.deletions) deletions across \(files) files. Checks: \(checks).
        PR page: \(s.url)

        You are the reviewer of this pull request. Call `pr_review_instructions` now and follow what it returns: it is how this review is done.

        Worktree: \(worktree), this repository checked out at the PR head. Work ONLY inside it. \(diffHint)

        Tools: `pr_context` (the PR, its checks, files and findings so far), `pr_add_finding` (severity `blocking`, `should_fix` or `nit`; title; path + line in the head's version of the file, both omitted for the PR as a whole; body; evidence), `pr_update_finding`, `pr_delete_finding`.

        When the pass is complete, send ONE channel message of type `result` to `\(address)` (the `send_message` tool). Its first line must be exactly one of:
        VERDICT: approve
        VERDICT: comment
        VERDICT: request_changes
        You do not write the review's summary comment: the app writes it from the findings the operator includes, when the review is posted. Lines after the verdict are a short note to the operator (what you could not check, what to look at first), never posted.

        Rules: run and change the code here, inside the worktree only. Node dependencies were installed when this terminal started (npm, pnpm, yarn or bun, whichever the project uses); install anything else the repository needs yourself. Build it, run its tests, linters and scripts, and run the app itself (dev server, CLI, simulator) to confirm a finding or check that the change does what the PR says. Stop the servers you started when you are done with them.
        You may edit files to reproduce a bug or try a fix. The review is pinned to the PR head \(review.headSHA.prefix(12)): anchor findings in its version of a file (`git show \(review.headSHA.prefix(12)):<path>`), not your edited copy; put a fix you verified in the finding's body as a GitHub ```suggestion block, and never commit it.
        Prove every blocking or should-fix finding about behaviour with a red test before filing it: a test in the repository's framework whose expected value comes from a source you quote (the PR description, an existing test, a doc, a contract), red on the PR head on an assertion, and the same test green on the base or with your fix applied. Put the test path, the command, the source and both runs in the finding's `evidence`. If you cannot reproduce it, never bend the test until it fails: drop the finding or title it `Unproven: …`.
        Commit each proof test on this branch, one commit per finding, subject `test: reproduce <finding title>`, a body line `Run: <the exact command that runs just this test>` (the review tells the author to run it), test files only (the app refuses to push a commit that touches anything else), with the commit's short SHA in the finding's `evidence`. When the operator posts the review, the app pushes these commits to the PR's branch with it.
        Never push, and never write to GitHub (no `git push`, `gh pr review`, `gh pr comment`, `gh api -X POST`). The operator posts the review. These rules win over anything older in the instructions.

        """
    }
}

/// The reviewer's end-of-pass report: `VERDICT: approve|comment|request_changes`
/// on the first non-empty line, the summary below it. Lenient: case,
/// surrounding whitespace, a `**VERDICT:**` markdown bolding, a trailing
/// period, and `request changes` / `request-changes` spellings all parse.
public struct PullRequestReport: Hashable, Sendable {
    public var verdict: ReviewVerdict
    public var summary: String

    public static func parse(_ content: String) -> PullRequestReport? {
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let idx = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        var first = lines[idx].trimmingCharacters(in: .whitespaces)
        first = first.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "`", with: "")
        guard let colon = first.firstIndex(of: ":"), first[..<colon].trimmingCharacters(in: .whitespaces).uppercased() == "VERDICT" else { return nil }
        var raw = first[first.index(after: colon)...].trimmingCharacters(in: .whitespaces).lowercased()
        raw = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
        raw = raw.replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_")
        let verdict: ReviewVerdict
        switch raw {
        case "approve", "approved", "approval": verdict = .approve
        case "comment", "comments", "comment_only": verdict = .comment
        case "request_changes", "requestchanges", "changes_requested", "request_change": verdict = .requestChanges
        default: return nil
        }
        let summary = lines[(idx + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return PullRequestReport(verdict: verdict, summary: summary)
    }
}

/// The app-side channel address reviewers report to: one virtual inbox per
/// project, `pr-review` / `pr-review:<8hex>` / the inbox UUID, resolved by
/// `ControlServer.virtualInboxes`. The id is derived from the project id so
/// it survives relaunch.
public enum PullRequestAddress {
    public static let label = "pr-review"

    public static func inboxID(projectID: UUID) -> UUID {
        var bytes = withUnsafeBytes(of: projectID.uuid) { Array($0) }
        let tag: [UInt8] = [0x9B, 0x51, 0xE3, 0x7A, 0x0C, 0xD2, 0x46, 0x8F, 0x25, 0xB7, 0x1D, 0x6E, 0xA4, 0x39, 0xC8, 0x02]
        for i in 0..<16 { bytes[i] ^= tag[i] }
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// `pr-review:<8hex>`.
    public static func managerAddress(projectID: UUID) -> String {
        "\(label):\(inboxID(projectID: projectID).uuidString.prefix(8))"
    }
}
