import Foundation

/// One file's changes against the last commit, for the file viewer's diff.
public enum GitFileDiff: Equatable, Sendable {
    /// `git diff` output (unified, no color; 3 lines of context, or the
    /// whole file with `FileDiff.wholeFileContext`).
    case diff(String)
    /// Not tracked yet: the whole file is new.
    case untracked(String)
    /// Tracked and unchanged, or a binary change there's nothing to show of.
    case unchanged
    /// Outside a git repository.
    case notInRepo

    /// The empty tree, for a repository with no commit yet.
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    /// What changed in `path` (absolute) since HEAD: staged and unstaged
    /// edits together, i.e. the file on disk against the last commit. Runs
    /// git synchronously: call it off the main actor.
    public static func load(path: String, context: Int = 3) -> GitFileDiff {
        let folder = (path as NSString).deletingLastPathComponent
        let base = ["--no-optional-locks", "-c", "core.quotePath=false"]
        let head = Worktrees.runGit(args: base + ["rev-parse", "--verify", "-q", "HEAD"], cwd: folder)
        if head.exit != 0 {
            let inside = Worktrees.runGit(args: base + ["rev-parse", "--is-inside-work-tree"], cwd: folder)
            guard inside.exit == 0 else { return .notInRepo }
        }
        let against = head.exit == 0 ? "HEAD" : emptyTree
        let diff = Worktrees.runGit(
            args: base + ["diff", "--no-color", "--no-ext-diff", "-U\(context)", against, "--", path], cwd: folder)
        guard diff.exit == 0 else { return .notInRepo }
        if !diff.stdout.isEmpty {
            return diff.stdout.contains("\n@@") || diff.stdout.hasPrefix("@@") ? .diff(diff.stdout) : .unchanged
        }
        let untracked = Worktrees.runGit(args: base + ["ls-files", "--others", "--exclude-standard", "--", path], cwd: folder)
        guard !untracked.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              GitChanges.countLines(atPath: path) != nil,
              let text = try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8) else { return .unchanged }
        return .untracked(text)
    }
}
