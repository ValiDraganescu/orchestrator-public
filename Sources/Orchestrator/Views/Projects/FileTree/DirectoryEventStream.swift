import Foundation
import OrchestratorCore

/// The file tree's and the Changes list's view of a checkout's disk:
/// which folders had entries added, removed or renamed, delivered on the
/// main queue. A subscription to `CheckoutWatcher`, so nothing git ignores
/// is watched (a change inside `target/` or `node_modules/` never arrives:
/// the tree's Reload from Disk re-lists those), and every view of one
/// checkout shares one stream. Starting and stopping run off main
/// (knowledge `fsevents-calls-block-main`). Stops when released.
final class DirectoryEventStream {
    /// `directories`: folders whose listing changed, real paths, no
    /// trailing slash. `rescanAll`: events were dropped (or a folder stopped
    /// being ignored), so every folder may have changed. A batch with
    /// neither still means something changed: a file's content, or git's
    /// index and HEAD when `interest.gitState`.
    typealias Handler = (_ directories: Set<String>, _ rescanAll: Bool) -> Void

    private let token: CheckoutWatchToken

    init(path: String, interest: WatchInterest = WatchInterest(spineFiles: .none), handler: @escaping Handler) {
        let box = MainHandler(handler)
        token = CheckoutWatcher.shared.watch(path, interest: interest, queue: .main) { batch in
            var folders = Set<String>()
            for change in batch.changes {
                if let folder = change.folder { folders.insert(folder) }
            }
            box.handler(folders, batch.rescan)
        }
    }

    deinit { token.cancel() }

    /// Carries the main-queue handler into the watcher's `@Sendable` closure:
    /// it is only ever called on the main queue.
    private final class MainHandler: @unchecked Sendable {
        let handler: Handler
        init(_ handler: @escaping Handler) { self.handler = handler }
    }
}
