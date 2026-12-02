import Foundation

/// Who made each linked worktree (`RootProject.worktreeOwners`): the
/// checkout of the agent that called `create_worktree`, or that spawned an
/// agent into the worktree. The worktree picker nests a worktree under its
/// owner; recorded here because the agent that made it (and the agents in
/// it) usually close long before the worktree goes.
extension RootProject {
    /// The checkout `session` works in (normalized): its worktree, else the
    /// project root.
    public func checkoutKey(of session: TerminalSession) -> String {
        WorktreeTeamGrouping.normalize(session.worktreePath.flatMap { $0.isEmpty ? nil : $0 } ?? cwd)
    }

    /// Records that the agent `owner` made `worktree`. The first record
    /// wins (a later agent spawned into it isn't its maker), and a
    /// worktree never owns itself. Returns whether anything changed.
    @discardableResult
    public func recordWorktreeOwner(worktree: String, owner: TerminalSession) -> Bool {
        guard owner.isClaudeTerminal else { return false }
        let key = WorktreeTeamGrouping.normalize(worktree)
        let ownerKey = checkoutKey(of: owner)
        guard key != ownerKey, key != WorktreeTeamGrouping.normalize(cwd), worktreeOwners[key] == nil else { return false }
        worktreeOwners[key] = ownerKey
        return true
    }

    /// Owners of worktrees still on disk — what `Store.save` writes, so
    /// removed worktrees don't pile up in `state.json`.
    public var liveWorktreeOwners: [String: String] {
        worktreeOwners.filter { FileManager.default.fileExists(atPath: $0.key) }
    }
}

/// Owners of worktrees an agent made outside Orchestrator's tools: `git
/// worktree add` from its Bash, or Claude Code's own isolated subagents
/// (`.claude/worktrees/`). Nothing recorded those, so they're read off git:
/// the branch's first reflog entry says what it was created from.
public enum WorktreeOwnerInference {
    /// One linked worktree's facts, read off git.
    public struct Origin: Equatable, Sendable {
        /// What the branch was created from (`feat/x`, `origin/main`,
        /// `HEAD`), nil when there's no branch or no reflog.
        public var source: String?
        /// The commit the branch was created at.
        public var createdAt: String?
        public init(source: String?, createdAt: String?) {
            self.source = source
            self.createdAt = createdAt
        }
    }

    /// Owners (normalized worktree path → normalized checkout path) for the
    /// worktrees in `linked` that have no record in `known` and sit outside
    /// `<project>-worktrees/`: everything Orchestrator makes goes there and
    /// is recorded when an agent made it, so an unrecorded worktree there
    /// is one the user made (top level). The owner is the checkout of the
    /// branch it was created from, the checkout whose HEAD it was created
    /// at when made from `HEAD`, else the main checkout. Pure.
    public static func owners(
        repoPath: String,
        mainBranch: String?,
        linked: [LinkedWorktree],
        known: Set<String>,
        origin: (LinkedWorktree) -> Origin,
        head: (String) -> String?
    ) -> [String: String] {
        let rootKey = WorktreeTeamGrouping.normalize(repoPath)
        let ours = ((rootKey as NSString).deletingLastPathComponent as NSString)
            .appendingPathComponent("\((rootKey as NSString).lastPathComponent)-worktrees") + "/"
        var out: [String: String] = [:]
        for wt in linked {
            let key = WorktreeTeamGrouping.normalize(wt.path)
            guard key != rootKey, !known.contains(key), !(key + "/").hasPrefix(ours) else { continue }
            let others = linked.filter { WorktreeTeamGrouping.normalize($0.path) != key && WorktreeTeamGrouping.normalize($0.path) != rootKey }
            let from = origin(wt)
            var owner = rootKey
            if let source = from.source.map({ $0.hasPrefix("refs/heads/") ? String($0.dropFirst(11)) : $0 }) {
                if source == mainBranch {
                    owner = rootKey
                } else if let other = others.first(where: { $0.branch == source }) {
                    owner = WorktreeTeamGrouping.normalize(other.path)
                } else if source == "HEAD", let sha = from.createdAt,
                          let other = others.first(where: { head($0.path) == sha }) {
                    owner = WorktreeTeamGrouping.normalize(other.path)
                }
            }
            out[key] = owner
        }
        return out
    }

    /// `owners` read off the repo's git. Spawns git: off-main only.
    public static func owners(repoPath: String, mainBranch: String?, linked: [LinkedWorktree], known: Set<String>) -> [String: String] {
        owners(
            repoPath: repoPath, mainBranch: mainBranch, linked: linked, known: known,
            origin: { wt in
                guard let branch = wt.branch else { return Origin(source: nil, createdAt: nil) }
                let r = Worktrees.runGit(args: ["reflog", "show", "--format=%H%x09%gs", "refs/heads/\(branch)", "--"], cwd: repoPath)
                return parseCreation(r.exit == 0 ? r.stdout : "")
            },
            head: { path in
                let r = Worktrees.runGit(args: ["rev-parse", "HEAD"], cwd: path)
                return r.exit == 0 ? r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            }
        )
    }

    /// The oldest entry of `reflog show --format=%H%x09%gs` (newest first):
    /// `<sha>\tbranch: Created from <source>`.
    public static func parseCreation(_ reflog: String) -> Origin {
        guard let last = reflog.split(separator: "\n").last(where: { !$0.isEmpty }) else { return Origin(source: nil, createdAt: nil) }
        let parts = last.split(separator: "\t", maxSplits: 1).map(String.init)
        let sha = parts.first
        let marker = "Created from "
        guard parts.count == 2, let range = parts[1].range(of: marker) else { return Origin(source: nil, createdAt: sha) }
        let source = parts[1][range.upperBound...].trimmingCharacters(in: .whitespaces)
        return Origin(source: source.isEmpty ? nil : source, createdAt: sha)
    }
}

extension RootProject {
    /// Takes the inferred owners of worktrees that still have no record
    /// (a record made meanwhile by `create_worktree` wins).
    public func adoptInferredWorktreeOwners(_ inferred: [String: String]) {
        let missing = inferred.filter { worktreeOwners[$0.key] == nil }
        guard !missing.isEmpty else { return }
        worktreeOwners.merge(missing) { old, _ in old }
    }
}
