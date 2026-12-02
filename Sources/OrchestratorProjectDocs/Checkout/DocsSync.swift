import Foundation

/// Where the docs branch stands against its remote, read with a few local git
/// calls (no network): the last commit, and whether `project-docs` has an
/// upstream and how far ahead of it the branch is.
public struct DocsSyncStatus: Equatable, Sendable {
    public struct Commit: Equatable, Sendable {
        public var hash: String
        public var date: Date
        public var subject: String

        public init(hash: String, date: Date, subject: String) {
            self.hash = hash
            self.date = date
            self.subject = subject
        }
    }

    public enum Remote: Equatable, Sendable {
        /// The repository has no `origin`.
        case noRemote
        /// There is an `origin`, but `project-docs` has no upstream: nothing is pushed.
        case notPublished
        /// The branch has an upstream (`origin/project-docs`); `ahead` commits are not on it yet.
        case published(upstream: String, ahead: Int)
    }

    public var lastCommit: Commit?
    public var remote: Remote

    public init(lastCommit: Commit?, remote: Remote) {
        self.lastCommit = lastCommit
        self.remote = remote
    }
}

/// What the status strip under the docs pages says: the first of these that applies.
public enum DocsSyncState: Equatable, Sendable {
    case held(DocsAutoCommit.HoldReason)
    case commitFailed(String)
    case noRemote
    case notPublished
    case pushFailed(String)
    /// Commits the upstream lacks; the next docs commit pushes them.
    case waiting(ahead: Int, upstream: String)
    case pushed(upstream: String)

    /// - `pushError`: why the last push failed, until one succeeds.
    public static func make(status: DocsSyncStatus?, outcome: DocsAutoCommit.Outcome?, pushError: String?) -> DocsSyncState? {
        switch outcome {
        case .held(let reason): return .held(reason)
        case .failed(let reason): return .commitFailed(reason)
        default: break
        }
        guard let status else { return nil }
        switch status.remote {
        case .noRemote: return .noRemote
        case .notPublished: return .notPublished
        case .published(let upstream, let ahead):
            if ahead > 0, let pushError { return .pushFailed(pushError) }
            return ahead > 0 ? .waiting(ahead: ahead, upstream: upstream) : .pushed(upstream: upstream)
        }
    }
}

/// The docs branch and its remote: the status read, and Publish.
public struct DocsSync: Sendable {
    public static let remote = "origin"

    public var git: DocsGit

    public init(git: DocsGit = DocsGit()) {
        self.git = git
    }

    /// Three or four short local git calls in the docs worktree. Call off main.
    public func status(docs: URL) async -> DocsSyncStatus {
        async let logged = git.run(["log", "-1", "--format=%H%x00%ct%x00%s"], in: docs, probe: true)
        async let origin = git.run(["config", "--get", "remote.\(DocsSync.remote).url"], in: docs, probe: true)
        async let tracking = git.run(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"], in: docs, probe: true)
        let (log, url, upstream) = await (logged, origin, tracking)

        var commit: DocsSyncStatus.Commit?
        let fields = log.trimmed.split(separator: "\0", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        if log.ok, fields.count == 3, let seconds = TimeInterval(fields[1]) {
            commit = .init(hash: fields[0], date: Date(timeIntervalSince1970: seconds), subject: fields[2])
        }
        if upstream.ok, !upstream.trimmed.isEmpty {
            let ahead = await git.run(["rev-list", "--count", "@{u}..HEAD"], in: docs, probe: true)
            return DocsSyncStatus(lastCommit: commit, remote: .published(upstream: upstream.trimmed, ahead: Int(ahead.trimmed) ?? 0))
        }
        let hasRemote = url.ok && !url.trimmed.isEmpty
        return DocsSyncStatus(lastCommit: commit, remote: hasRemote ? .notPublished : .noRemote)
    }

    /// The operator's Publish: `git push -u origin refs/heads/project-docs`
    /// from the docs worktree. Never forced. From then on the branch has an
    /// upstream and `DocsAutoCommit` pushes after each commit. Returns nil on
    /// success, else the failure as git worded it.
    public func publish(docs: URL) async -> String? {
        let head = await git.run(["symbolic-ref", "--short", "-q", "HEAD"], in: docs, probe: true)
        guard head.ok, head.trimmed == ProjectDocs.branch else {
            return "\(docs.path) is not on the \(ProjectDocs.branch) branch"
        }
        // The repository's hooks are for code (as for every docs push).
        let pushed = await git.run(["push", "-u", "--no-verify", DocsSync.remote, "refs/heads/\(ProjectDocs.branch)"],
                                   in: docs, timeout: 180)
        if pushed.ok { return nil }
        return pushed.detail.isEmpty ? "git push failed (exit \(pushed.status))" : pushed.detail
    }
}
