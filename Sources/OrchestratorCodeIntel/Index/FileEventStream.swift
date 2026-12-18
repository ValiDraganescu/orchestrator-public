import Foundation
import OrchestratorCore

/// File-level changes in a worktree: which files were created, changed or
/// removed, delivered on the main queue. `rescan` = events were dropped (or
/// a folder stopped being ignored) and anything may have changed.
///
/// A subscription to `CheckoutWatcher` (Core): nothing git ignores is
/// watched, so a build's `target/` or `node_modules/` sends nothing, and the
/// worktree's file tree, Changes list and this index share one stream.
/// Starting and stopping run off main (knowledge `fsevents-calls-block-main`).
final class FileEventStream {
    struct Change: Hashable {
        enum Kind: Int { case created = 1, changed = 2, deleted = 3 }
        let path: String
        let kind: Kind
    }

    typealias Handler = (_ changes: [Change], _ rescan: Bool) -> Void

    private let token: CheckoutWatchToken

    init(path: String, handler: @escaping Handler) {
        let box = MainHandler(handler)
        token = CheckoutWatcher.shared.watch(path, interest: WatchInterest(spineFiles: .all), queue: .main) { batch in
            var changes: [Change] = []
            for change in batch.changes where !change.isDirectory {
                let kind: Change.Kind
                switch change.kind {
                case .created: kind = .created
                case .modified: kind = .changed
                case .removed: kind = .deleted
                }
                changes.append(Change(path: change.path, kind: kind))
            }
            guard !changes.isEmpty || batch.rescan else { return }
            box.handler(changes, batch.rescan)
        }
    }

    deinit { token.cancel() }

    /// Carries the main-queue handler into the watcher's `@Sendable` closure.
    private final class MainHandler: @unchecked Sendable {
        let handler: Handler
        init(_ handler: @escaping Handler) { self.handler = handler }
    }
}
