import Foundation
import os

/// Commits every change in a project's docs folder to `project-docs` on its
/// own: FSEvents on the folder → quiet for `debounce` seconds → `git add -A`
/// + commit in the docs worktree → `git push` when the branch has an upstream
/// (the operator gives it one with Publish, `DocsSync.publish`; never before).
/// Agents never run git there.
///
/// One instance per ready project, owned by the model layer. Nothing here
/// touches the main actor: the watcher has its own queue, git runs through
/// `DocsGit`, and `onOutcome` is called off main (hop to publish).
public final class DocsAutoCommit: @unchecked Sendable {
    public enum HoldReason: Equatable, Sendable {
        /// The folder is not (or no longer) a checkout of `project-docs`.
        case notOnDocsBranch
        /// The main checkout is on a branch that still tracks the folder, so
        /// git wrote that branch's old copy over the docs. Nothing is
        /// committed until the main checkout leaves it; the files git removes
        /// on the way out are then restored from `project-docs`.
        case mainCheckoutTracksFolder
    }

    /// What happened to the push after a commit.
    public enum Push: Equatable, Sendable {
        /// The branch has no upstream: nothing is pushed until the operator publishes it (`DocsSync.publish`).
        case noUpstream
        case pushed
        /// The push failed; the reason as git worded it.
        case failed(String)
    }

    public enum Outcome: Equatable, Sendable {
        case nothingToCommit
        case committed(message: String, push: Push)
        /// Nothing to commit, but earlier commits were not on the upstream yet
        /// (a push that failed, a branch just published): they were pushed now, or not.
        case pushedPending(Push)
        case held(HoldReason)
        case failed(String)
    }

    /// Runs right before a commit, only when there is something to commit
    /// (the model layer rebuilds `knowledge/INDEX.md` here). Gets the docs folder.
    public typealias BeforeCommit = @Sendable (URL) async -> Void
    /// Runs on every pass, before the status is read, so what it writes is
    /// committed by that pass even when nothing else changed (the model layer
    /// brings `knowledge/INDEX.md` up to date here). It must leave a file that
    /// is already current alone: a file rewritten on every pass would start
    /// the next pass, for ever.
    public typealias Upkeep = @Sendable (URL) async -> Void

    public let mainCheckout: URL
    public let folder: String
    public let docs: URL

    private let git: DocsGit
    private let beforeCommit: BeforeCommit?
    private let upkeep: Upkeep?
    private let onOutcome: (@Sendable (Outcome) -> Void)?
    private let gate = Gate()
    private let lock = NSLock()
    private var watcher: DocsFolderWatcher?
    private let debounce: TimeInterval
    private static let log = Logger(subsystem: "com.orchestrator.project-docs", category: "auto-commit")

    public init(mainCheckout: URL, folder: String = DocsSettings.defaultFolder, debounce: TimeInterval = 3,
                git: DocsGit = DocsGit(), beforeCommit: BeforeCommit? = nil, upkeep: Upkeep? = nil,
                onOutcome: (@Sendable (Outcome) -> Void)? = nil) {
        self.mainCheckout = mainCheckout
        self.folder = DocsSettings.normalizedFolder(folder) ?? DocsSettings.defaultFolder
        self.docs = mainCheckout.appendingPathComponent(self.folder, isDirectory: true)
        self.debounce = debounce
        self.git = git
        self.beforeCommit = beforeCommit
        self.upkeep = upkeep
        self.onOutcome = onOutcome
    }

    deinit { watcher?.stop() }

    public var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return watcher != nil
    }

    /// Starts watching, and commits whatever changed while nobody watched.
    public func start() {
        lock.lock()
        guard watcher == nil else { lock.unlock(); return }
        let watcher = DocsFolderWatcher(folder: docs, debounce: debounce) { [weak self] in
            guard let self else { return }
            Task.detached(priority: .utility) { await self.commitNow() }
        }
        self.watcher = watcher
        lock.unlock()
        watcher.start()
        Task.detached(priority: .utility) { [weak self] in await self?.commitNow() }
    }

    /// Stops watching. A commit already under way finishes; pending changes
    /// wait for the next `start` (or `commitNow`).
    public func stop() {
        lock.lock()
        let watcher = self.watcher
        self.watcher = nil
        lock.unlock()
        watcher?.stop()
    }

    /// Commits now, without waiting for the folder to go quiet. Runs are
    /// serialized: a second call waits for the first.
    @discardableResult
    public func commitNow() async -> Outcome {
        await gate.enter()
        let outcome = await commitOnce()
        await gate.leave()
        if case .failed(let reason) = outcome { DocsAutoCommit.log.error("docs commit failed: \(reason, privacy: .public)") }
        onOutcome?(outcome)
        return outcome
    }

    // MARK: - One pass (inside the gate)

    private func commitOnce() async -> Outcome {
        let head = await git.run(["symbolic-ref", "--short", "-q", "HEAD"], in: docs, probe: true)
        guard head.ok, head.trimmed == ProjectDocs.branch else { return .held(.notOnDocsBranch) }

        // A code branch from before the migration still tracks the folder.
        // The folder is excluded, so checking that branch out in the main
        // checkout overwrites the docs with its copy: never commit that.
        let shadow = await git.run(["ls-tree", "-r", "--name-only", "-z", "HEAD", "--", folder + "/"], in: mainCheckout, probe: true)
        let shadowed = shadow.ok ? shadow.nulSeparated.map { String($0.dropFirst(folder.count + 1)) } : []
        let marker = await shadowMarker()
        if !shadowed.isEmpty {
            if let marker { try? shadowed.joined(separator: "\0").write(to: marker, atomically: true, encoding: .utf8) }
            return .held(.mainCheckoutTracksFolder)
        }
        if let marker, let saved = try? String(contentsOf: marker, encoding: .utf8) {
            await restore(saved.split(separator: "\0").map(String.init))
            try? FileManager.default.removeItem(at: marker)
        }

        // Upkeep the pass commits with the rest, or on its own: the ignore
        // lines a checkout from an older app lacks, a dropping an earlier
        // commit tracked (untracked here, the file stays on disk), the index.
        try? DocsSeed.ensureIgnores(docs)
        await untrackDroppings()
        await upkeep?(docs)

        let status = await git.run(["status", "--porcelain", "-z"], in: docs)
        guard status.ok else { return .failed("git status: \(status.detail)") }
        guard !status.stdout.isEmpty else { return await pushPending() }

        await beforeCommit?(docs)
        let added = await git.run(["add", "-A"], in: docs)
        guard added.ok else { return .failed("git add: \(added.detail)") }
        let staged = await git.run(["diff", "--cached", "--name-only", "-z"], in: docs)
        guard staged.ok else { return .failed("git diff: \(staged.detail)") }
        let paths = staged.nulSeparated
        guard !paths.isEmpty else { return await pushPending() }
        let message = DocsAutoCommit.message(for: paths)
        // The repository's hooks are for code; the docs branch skips them.
        let committed = await git.run(["commit", "-q", "--no-verify", "-m", message], in: docs)
        guard committed.ok else { return .failed("git commit: \(committed.detail)") }

        guard await hasUpstream() else { return .committed(message: message, push: .noUpstream) }
        return .committed(message: message, push: await push())
    }

    private func hasUpstream() async -> Bool {
        await git.run(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"], in: docs, probe: true).ok
    }

    /// `git push` to the upstream. Never forced; the repository's hooks are for code.
    private func push() async -> Push {
        let pushed = await git.run(["push", "-q", "--no-verify"], in: docs, timeout: 120)
        guard !pushed.ok else { return .pushed }
        DocsAutoCommit.log.error("docs push failed: \(pushed.detail, privacy: .public)")
        return .failed(pushed.detail)
    }

    /// Nothing to commit: commits the upstream lacks (an earlier push failed,
    /// the branch was just published) go out now.
    private func pushPending() async -> Outcome {
        guard await hasUpstream() else { return .nothingToCommit }
        let ahead = await git.run(["rev-list", "--count", "@{u}..HEAD"], in: docs, probe: true)
        guard ahead.ok, (Int(ahead.trimmed) ?? 0) > 0 else { return .nothingToCommit }
        return .pushedPending(await push())
    }

    /// Takes `.DS_Store` and the like out of the index when an earlier commit
    /// tracked them. The files stay on disk, ignored from now on.
    private func untrackDroppings() async {
        let tracked = await git.run(["ls-files", "-z", "--"] + DocsSeed.droppingPathspecs, in: docs, probe: true)
        let paths = tracked.ok ? tracked.nulSeparated : []
        var index = 0
        while index < paths.count {
            let chunk = Array(paths[index..<min(index + 100, paths.count)])
            index += 100
            let removed = await git.run(["rm", "--cached", "-q", "--ignore-unmatch", "--"] + chunk, in: docs)
            if !removed.ok { DocsAutoCommit.log.error("docs untrack failed: \(removed.detail, privacy: .public)") }
        }
    }

    /// `docs: <up to three paths> (+N more)`.
    static func message(for paths: [String], shown: Int = 3) -> String {
        var message = "docs: " + paths.prefix(shown).joined(separator: ", ")
        if paths.count > shown { message += " (+\(paths.count - shown) more)" }
        return message
    }

    /// Where the paths a shadowing branch wrote are remembered (the docs
    /// worktree's own git directory, so it survives a relaunch).
    private func shadowMarker() async -> URL? {
        let gitDirectory = await git.run(["rev-parse", "--absolute-git-dir"], in: docs)
        guard gitDirectory.ok, !gitDirectory.trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: gitDirectory.trimmed, isDirectory: true).appendingPathComponent("orc-docs-shadowed")
    }

    /// Leaving a branch that tracked the folder, git deleted the files that
    /// branch had there. Brings back the ones `project-docs` has.
    private func restore(_ paths: [String]) async {
        let fm = FileManager.default
        let missing = paths.filter { !fm.fileExists(atPath: docs.appendingPathComponent($0).path) }
        guard !missing.isEmpty else { return }
        let tracked = Set(await git.run(["ls-tree", "-r", "--name-only", "-z", "HEAD"], in: docs).nulSeparated)
        let wanted = missing.filter(tracked.contains)
        var index = 0
        while index < wanted.count {
            let chunk = Array(wanted[index..<min(index + 100, wanted.count)])
            index += 100
            let restored = await git.run(["checkout", "-q", "HEAD", "--"] + chunk, in: docs)
            if !restored.ok { DocsAutoCommit.log.error("docs restore failed: \(restored.detail, privacy: .public)") }
        }
    }

    /// Lets one commit pass run at a time; the others wait in order.
    private actor Gate {
        private var busy = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func enter() async {
            guard busy else { busy = true; return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func leave() {
            if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
        }
    }
}
