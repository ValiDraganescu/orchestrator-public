import Foundation

/// File changes in a checkout, without watching anything git ignores
/// (`WatchPlan`): the one watcher of the file tree, the Changes list, the
/// code index and Security's lockfile watch. Every subscriber of a checkout
/// shares one `CheckoutRootWatch` (one FSEvents stream, one kqueue source per
/// spine folder), made with the first subscription and torn down with the
/// last. A change inside an ignored folder is never seen: the file tree
/// offers Reload from Disk for those.
///
/// Everything runs off main: each checkout has its own serial queue, where
/// its stream is started and stopped (synchronous calls to `fseventsd`,
/// seconds when it is busy; knowledge `fsevents-calls-block-main`) and git
/// is asked what it ignores. A batch is delivered on the subscriber's queue.
public final class CheckoutWatcher: @unchecked Sendable {
    public static let shared = CheckoutWatcher()

    private let lock = NSLock()
    private var roots: [String: CheckoutRootWatch] = [:]

    init() {}

    /// Starts following `root` for this subscriber. The subscription lasts
    /// until the token is cancelled or released.
    public func watch(_ root: String, interest: WatchInterest, queue: DispatchQueue,
                      handler: @escaping @Sendable (CheckoutChangeBatch) -> Void) -> CheckoutWatchToken {
        let key = WatchPlan.realPath(root)
        let id = UUID()
        lock.lock()
        let watch: CheckoutRootWatch
        if let existing = roots[key] {
            watch = existing
        } else {
            watch = CheckoutRootWatch(root: key)
            roots[key] = watch
        }
        // Under the lock: a last subscriber leaving can't stop this watch
        // between finding it and joining it.
        watch.add(CheckoutRootWatch.Subscriber(id: id, interest: interest, queue: queue, handler: handler))
        lock.unlock()
        return CheckoutWatchToken { [weak self] in self?.remove(id, from: key) }
    }

    private func remove(_ id: UUID, from key: String) {
        lock.lock()
        guard let watch = roots[key] else { lock.unlock(); return }
        let empty = watch.remove(id)
        if empty { roots[key] = nil }
        lock.unlock()
        if empty { watch.stop() }
    }
}

/// What a subscriber needs to hear about.
public struct WatchInterest: Sendable {
    /// Which files right inside a spine folder to follow for content
    /// changes (their creation and removal always arrive, as entries of
    /// their folder). Everything in a clean folder always arrives.
    public enum SpineFiles: Sendable {
        case none
        case all
        case named(@Sendable (String) -> Bool)
    }

    public var spineFiles: SpineFiles
    /// The git dir's `index` and `HEAD` changed (stage, commit, checkout):
    /// `CheckoutChangeBatch.gitState`.
    public var gitState: Bool

    public init(spineFiles: SpineFiles, gitState: Bool = false) {
        self.spineFiles = spineFiles
        self.gitState = gitState
    }

    func wants(fileNamed name: String) -> Bool {
        switch spineFiles {
        case .none: return false
        case .all: return true
        case .named(let match): return match(name)
        }
    }
}

/// One change on disk, in real paths (`/private/var/…`).
public struct CheckoutChange: Hashable, Sendable {
    public enum Kind: Int, Sendable { case created = 1, modified = 2, removed = 3 }
    public let path: String
    public let kind: Kind
    public let isDirectory: Bool
    /// The item appeared, disappeared or was renamed: the listing of the
    /// folder it is in changed.
    public let entriesChanged: Bool

    public init(path: String, kind: Kind, isDirectory: Bool, entriesChanged: Bool) {
        self.path = path
        self.kind = kind
        self.isDirectory = isDirectory
        self.entriesChanged = entriesChanged
    }

    /// The folder whose listing changed, when it did.
    public var folder: String? {
        entriesChanged ? (path as NSString).deletingLastPathComponent : nil
    }
}

public struct CheckoutChangeBatch: Sendable {
    public var changes: [CheckoutChange]
    /// Events were dropped, the root moved, or a folder git ignored before
    /// is watched now: anything (that isn't ignored) may have changed.
    public var rescan: Bool
    /// The git dir's `index` or `HEAD` changed (only to subscribers that
    /// asked for it).
    public var gitState: Bool

    public init(changes: [CheckoutChange], rescan: Bool, gitState: Bool) {
        self.changes = changes
        self.rescan = rescan
        self.gitState = gitState
    }
}

/// Ends a subscription when cancelled or released.
public final class CheckoutWatchToken: @unchecked Sendable {
    private let lock = NSLock()
    private var onCancel: (() -> Void)?

    init(onCancel: @escaping () -> Void) { self.onCancel = onCancel }

    public func cancel() {
        lock.lock()
        let action = onCancel
        onCancel = nil
        lock.unlock()
        action?()
    }

    deinit { cancel() }
}
