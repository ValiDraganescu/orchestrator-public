import Foundation
import OrchestratorCore

/// One checkout's pending git changes, for the Files sidebar: the Changes
/// list and the tree's git marks. Owned by `ProjectWorkspaceUI` (one per
/// checkout) and refreshed while Files mode shows: on every change under the
/// checkout that git doesn't ignore and on its git dir's `index` / `HEAD`
/// (`CheckoutWatcher`; `.git` itself isn't watched), plus a slow poll for
/// the rest (refs moved by a fetch, an ignore rule changed).
@MainActor
final class GitChangesModel: ObservableObject {
    let checkout: String
    @Published private(set) var set: GitChangeSet = .empty
    @Published private(set) var refreshing = false
    @Published private(set) var lastRefresh: Date?
    /// The last stage / unstage / discard failure, shown under the header.
    @Published var lastError: String?
    /// A pull (stash, pull, pop) is running.
    @Published private(set) var pulling = false
    /// The last pull's outcome, shown under the files bar until dismissed.
    @Published var pullOutcome: GitPull.Outcome?

    /// Absolute path → the change the tree marks it with.
    private(set) var fileMarks: [String: Mark] = [:]
    /// Absolute folder path → the rollup of every change under it.
    private(set) var folderMarks: [String: Mark] = [:]

    struct Mark: Hashable {
        var kind: GitChange.Kind
        var added = 0
        var deleted = 0
    }

    private var watcher: DirectoryEventStream?
    private var poll: Timer?
    private var inFlight = false
    private var again = false

    init(checkout: String) {
        self.checkout = checkout
    }

    func startWatching() {
        guard watcher == nil else { return }
        refresh()
        // Every file outside what git ignores (an ignored file is never in
        // git status), plus the git dir's index and HEAD (stage, commit,
        // checkout; `.git` itself is not watched).
        watcher = DirectoryEventStream(path: checkout, interest: WatchInterest(spineFiles: .all, gitState: true)) { [weak self] _, _ in
            self?.refresh()
        }
        poll = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stopWatching() {
        watcher = nil
        poll?.invalidate()
        poll = nil
    }

    /// Re-reads git off-main. A refresh asked for while one runs is folded
    /// into one more pass after it.
    func refresh() {
        if inFlight { again = true; return }
        inFlight = true
        refreshing = true
        let checkout = checkout
        Task.detached(priority: .utility) { [weak self] in
            let set = GitChanges.load(checkout: checkout)
            await self?.finish(set)
        }
    }

    private func finish(_ new: GitChangeSet) {
        inFlight = false
        refreshing = false
        lastRefresh = Date()
        if new != set {
            set = new
            PerfTrace.measure("git.marks", detail: "\(new.changes.count) changes \(checkout)") { rebuildMarks() }
        }
        if again {
            again = false
            refresh()
        }
    }

    private func rebuildMarks() {
        // An unstaged / untracked letter wins over the staged one: it's what
        // the file on disk is now, so staged changes go first.
        let ordered = set.changes.filter { $0.group == .staged } + set.changes.filter { $0.group != .staged }
        let marks = GitMarks(changes: ordered.map { change in
            ((checkout as NSString).appendingPathComponent(change.path),
             Mark(kind: change.kind, added: change.added ?? 0, deleted: change.deleted ?? 0))
        }, root: checkout)
        fileMarks = marks.files
        folderMarks = marks.folders
    }

    func absolutePath(of change: GitChange) -> String {
        (checkout as NSString).appendingPathComponent(change.path)
    }

    // MARK: Actions (git runs off-main, then the list refreshes)

    func stage(_ change: GitChange) { run { GitChanges.stage(change, checkout: $0) } }
    func unstage(_ change: GitChange) { run { GitChanges.unstage(change, checkout: $0) } }
    func discard(_ change: GitChange) { run { GitChanges.discard(change, checkout: $0) } }
    func stageAll() { run { GitChanges.stageAll(checkout: $0) } }
    func unstageAll() { run { GitChanges.unstageAll(checkout: $0) } }

    /// Stashes local changes, pulls, and pops them back (`GitPull`).
    /// Conflicts are left in the tree for the operator or an agent.
    func pull() {
        guard !pulling else { return }
        pulling = true
        pullOutcome = nil
        let checkout = checkout
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = GitPull.run(checkout: checkout)
            await self?.pullFinished(outcome)
        }
    }

    private func pullFinished(_ outcome: GitPull.Outcome) {
        pulling = false
        pullOutcome = outcome
        refresh()
    }

    private func run(_ action: @escaping @Sendable (String) -> Worktrees.GitResult) {
        let checkout = checkout
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = action(checkout)
            let error = result.exit == 0 ? nil : result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            await self?.actionFinished(error: error)
        }
    }

    private func actionFinished(error: String?) {
        lastError = error
        refresh()
    }
}
