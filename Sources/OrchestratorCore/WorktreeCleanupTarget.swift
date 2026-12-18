import Foundation

/// The worktree a cleanup sheet acts on. It names the worktree, not an
/// agent: a worktree can be cleaned up from the worktree picker with no
/// agent in it, and cleaning it up closes every terminal working in it.
/// `.sheet(item:)` needs `Identifiable`, so it's keyed on the path.
/// Lives in Core because `TerminalStore.worktreeCleanupTarget` is the
/// hoisted state property V1 binds the sheet to.
public struct WorktreeCleanupTarget: Identifiable, Equatable, Sendable {
    public let worktreePath: String
    /// nil for a detached HEAD: there's no branch to merge or delete.
    public let branch: String?
    public let rootPath: String
    public var id: String { WorktreeTeamGrouping.normalize(worktreePath) }

    public init(worktreePath: String, branch: String?, rootPath: String) {
        self.worktreePath = worktreePath
        self.branch = branch
        self.rootPath = rootPath
    }

    /// The worktree `session` works in; nil when it isn't in one.
    @MainActor
    public init?(session: TerminalSession, rootPath: String) {
        guard let path = session.worktreePath else { return nil }
        self.init(worktreePath: path, branch: session.worktreeBranch, rootPath: rootPath)
    }
}

extension RootProject {
    /// Worktrees this project's terminals still work in whose directory is
    /// gone: removed outside Orchestrator (`git worktree remove` from an
    /// agent, `rm -rf`). A filesystem probe only, so body-safe.
    @MainActor
    public func vanishedWorktreePaths(exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [String] {
        let rootKey = WorktreeTeamGrouping.normalize(cwd)
        return WorktreeTeamGrouping.worktreeKeys(in: self).filter { $0 != rootKey && !exists($0) }
    }

    /// The outermost sessions working in the worktree at `path` (each
    /// one's children go with it) — what a worktree cleanup closes.
    @MainActor
    public func sessions(inWorktree path: String) -> [TerminalSession] {
        let key = WorktreeTeamGrouping.normalize(path)
        let keys = WorktreeTeamGrouping.worktreeKeys(in: self)
        var out: [TerminalSession] = []
        func walk(_ list: [TerminalSession]) {
            for session in list {
                if session.worktreePath != nil,
                   WorktreeScope.of(session, keys: keys, rootPath: cwd) == .worktree(path: key) {
                    out.append(session)
                } else {
                    walk(session.children)
                }
            }
        }
        walk(children)
        return out
    }
}
