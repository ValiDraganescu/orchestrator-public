import Foundation

// The reviewer's reproduction tests go to the PR with the review. The
// reviewer commits each proof test on the review branch (test files only,
// never pushes); `PullRequestStore.postReview` pushes those commits to the
// PR's branch right before it posts the review, and the review body links
// them. When they can't be pushed (a fork that doesn't allow maintainer
// edits, the author pushed since, a commit that touches non-test code),
// the review still posts and carries them as a patch instead. Pure here;
// the store runs git and gh.

/// One commit the reviewer made on top of the PR head.
public struct ReviewerCommit: Hashable, Sendable {
    public var sha: String
    public var subject: String
    public var files: [String]
    /// The command that runs this test, from a `Run: <command>` line in the
    /// commit message (the skill asks the reviewer for one).
    public var run: String?

    public init(sha: String, subject: String, files: [String], run: String? = nil) {
        self.sha = sha
        self.subject = subject
        self.files = files
        self.run = run
    }

    /// Files in it that aren't tests.
    public var nonTestFiles: [String] { files.filter { !TestPaths.isTest($0) } }

    /// `git log --format=%x1e%H%x09%s%n%b%x1d --name-only` output: per
    /// commit, the hash and subject, the message body up to 0x1d, then the
    /// files.
    static func parseLog(_ text: String) -> [ReviewerCommit] {
        text.split(separator: "\u{1e}").compactMap { record in
            let halves = record.split(separator: "\u{1d}", maxSplits: 1, omittingEmptySubsequences: false)
            let message = halves.first.map(String.init) ?? ""
            let files = halves.count > 1 ? halves[1].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } : []
            let lines = message.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let first = lines.first else { return nil }
            let parts = first.split(separator: "\t", maxSplits: 1).map(String.init)
            guard let sha = parts.first, sha.count >= 7 else { return nil }
            let run = lines.dropFirst().lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { $0.lowercased().hasPrefix("run:") }
                .map { String($0.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
                .flatMap { $0.isEmpty ? nil : $0 }
            return ReviewerCommit(sha: sha, subject: parts.count > 1 ? parts[1] : "", files: files, run: run)
        }
    }
}

/// What counts as a test file: a test folder anywhere in the path, or a
/// test file name in the common conventions (JS/TS, Python, Go, Ruby,
/// Swift, JVM, Rust, C#), snapshots and fixtures included.
public enum TestPaths {
    static let folders: Set<String> = ["test", "tests", "__tests__", "spec", "specs", "__snapshots__", "__mocks__", "__fixtures__", "testdata", "fixtures", "e2e"]

    public static func isTest(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map { $0.lowercased() }
        guard let name = parts.last else { return false }
        for dir in parts.dropLast() {
            if folders.contains(dir) || dir.hasSuffix("tests") || dir.hasSuffix("-test") || dir.hasSuffix("_test") { return true }
        }
        if name.hasSuffix(".snap") { return true }
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        for suffix in [".test", ".spec", "_test", "_spec", "-test", "-spec"] where stem.hasSuffix(suffix) { return true }
        if stem.hasPrefix("test_") { return true }
        // FooTest.java, FooTests.swift, FooTest.kt, FooTests.cs
        if ["swift", "java", "kt", "cs", "scala", "groovy", "php"].contains(ext),
           stem != "test", stem != "tests", stem.hasSuffix("test") || stem.hasSuffix("tests") {
            return true
        }
        return false
    }
}

/// Where the PR's branch lives, read fresh at post time
/// (`gh pr view --json headRefName,headRefOid,isCrossRepository,…`).
public struct PushTarget: Hashable, Sendable {
    public var branch: String
    public var headSHA: String
    public var isCrossRepository: Bool
    public var owner: String
    public var repo: String
    public var maintainerCanModify: Bool

    public init(branch: String, headSHA: String, isCrossRepository: Bool, owner: String, repo: String, maintainerCanModify: Bool) {
        self.branch = branch
        self.headSHA = headSHA
        self.isCrossRepository = isCrossRepository
        self.owner = owner
        self.repo = repo
        self.maintainerCanModify = maintainerCanModify
    }
}

/// What happened to the reviewer's tests when the review was posted.
public enum TestPushOutcome: Hashable, Sendable {
    case none
    case pushed([ReviewerCommit])
    case notPushed(reason: String, commits: [ReviewerCommit])
}

public enum ReviewTestPush {
    public enum Decision: Equatable {
        case nothing
        /// `remote` is `origin` or the fork's URL.
        case push(remote: String, branch: String)
        /// Already on the branch: a retry after the push went out and the post failed.
        case alreadyPushed
        case refuse(String)
    }

    /// Whether to push `commits` (the reviewer's, on top of `reviewHead`;
    /// the worktree is at `localHead`) to `target`. Never a force push:
    /// a branch that moved since the review started is refused.
    public static func decide(commits: [ReviewerCommit], target: PushTarget, reviewHead: String, localHead: String, originURL: String?) -> Decision {
        guard !commits.isEmpty else { return .nothing }
        if let bad = commits.first(where: { !$0.nonTestFiles.isEmpty }) {
            let files = bad.nonTestFiles.prefix(3).map { "`\($0)`" }.joined(separator: ", ")
            return .refuse("commit \(bad.sha.prefix(7)) changes \(files), which \(bad.nonTestFiles.count == 1 ? "is" : "are") not a test file")
        }
        if target.headSHA == localHead { return .alreadyPushed }
        guard target.headSHA == reviewHead else {
            return .refuse("the branch moved since the review started (now at \(target.headSHA.prefix(7)))")
        }
        guard target.isCrossRepository else { return .push(remote: "origin", branch: target.branch) }
        guard target.maintainerCanModify else {
            return .refuse("the PR comes from \(target.owner)/\(target.repo), which doesn't allow edits by maintainers")
        }
        guard let url = forkURL(originURL: originURL, owner: target.owner, repo: target.repo) else {
            return .refuse("the fork's address could not be derived from origin")
        }
        return .push(remote: url, branch: target.branch)
    }

    /// The fork's URL in origin's style (SSH or HTTPS), so the same
    /// credentials push to it.
    static func forkURL(originURL: String?, owner: String, repo: String) -> String? {
        guard let origin = originURL?.trimmingCharacters(in: .whitespacesAndNewlines), !origin.isEmpty else { return nil }
        if origin.hasPrefix("https://") || origin.hasPrefix("http://") || origin.hasPrefix("ssh://") {
            guard let url = URL(string: origin), let host = url.host else { return nil }
            let scheme = url.scheme ?? "https"
            let user = url.user.map { "\($0)@" } ?? ""
            let port = url.port.map { ":\($0)" } ?? ""
            return "\(scheme)://\(user)\(host)\(port)/\(owner)/\(repo).git"
        }
        // scp-like: git@github.com:owner/repo.git
        guard let colon = origin.firstIndex(of: ":") else { return nil }
        return "\(origin[..<colon]):\(owner)/\(repo).git"
    }

    public static let heading = "### Tests reproducing these findings"
    /// GitHub caps a review body at 65 536 characters; a patch past this
    /// is listed, not inlined.
    static let patchLimit = 40_000

    /// The review body's section about the tests, nil when there were none:
    /// the commits, then the author's exact steps (get the tests onto the
    /// branch, watch them fail, fix, push). `branch` is the PR's head branch.
    public static func section(_ outcome: TestPushOutcome, prURL: String, branch: String, patch: String?) -> String? {
        let base = prURL.hasSuffix("/") ? String(prURL.dropLast()) : prURL
        var lines = [heading, ""]
        let commits: [ReviewerCommit]
        let getThem: [String]
        switch outcome {
        case .none:
            return nil
        case .pushed(let pushed):
            commits = pushed
            lines.append("Pushed to this branch. Each one fails until its finding is fixed:")
            lines += pushed.map { "- [`\($0.sha.prefix(7))`](\(base)/commits/\($0.sha)) \($0.subject)" }
            getThem = [
                "1. **Pull the tests into your branch:**",
                "   ```sh",
                "   git switch \(branch)",
                "   git pull --rebase origin \(branch)",
                "   ```",
            ]
        case .notPushed(let reason, let kept):
            commits = kept
            lines.append("Not pushed to this branch (\(reason)), so they are attached below. Each one fails until its finding is fixed:")
            lines += kept.map { "- `\($0.sha.prefix(7))` \($0.subject)" }
            if let patch, !patch.isEmpty, patch.count <= patchLimit {
                getThem = [
                    "1. **Apply the tests to your branch:** save the patch below as `review-tests.patch`, then",
                    "   ```sh",
                    "   git switch \(branch)",
                    "   git am review-tests.patch",
                    "   ```",
                ]
            } else {
                getThem = [
                    "1. **Add the tests to your branch:** they are too large to attach here; the files are listed above, ask the reviewer for the patch.",
                ]
            }
        }
        let runs = commits.compactMap(\.run)
        var run = ["2. **Run them and watch them fail:**"]
        if runs.isEmpty {
            run.append("   run the test files above with the project's test command.")
        } else {
            run += ["   ```sh"] + runs.map { "   \($0)" } + ["   ```"]
        }
        lines += [""] + getThem + run + [
            "3. **Fix the code until they pass.** Change the code, not the tests; if you think a test is wrong, reply on its finding.",
            "4. **Commit the fix and push it to this pull request:**",
            "   ```sh",
            "   git add -A",
            "   git commit -m \"fix: <what you fixed>\"",
            "   git push origin \(branch)",
            "   ```",
        ]
        if case .notPushed = outcome, let patch, !patch.isEmpty, patch.count <= patchLimit {
            lines += ["", "<details><summary><code>review-tests.patch</code></summary>", "", "```diff", patch.trimmingCharacters(in: .newlines), "```", "", "</details>"]
        }
        return lines.joined(separator: "\n")
    }
}
