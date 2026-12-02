import CoreServices
import Foundation

/// FSEvents over a set of checkout roots, firing `onChange(checkoutPath)`
/// when a tracked file name (lockfile, manifest, Dockerfile, compose file)
/// changes anywhere under a root outside the skipped directories,
/// debounced (2 s by default) per checkout. Events are filtered and
/// delivered on a private serial queue, never on main; the callback hops
/// to its own actor. The Projects tab's `DirectoryEventStream` reports
/// directory-level events for one tree; this one needs file names across
/// many roots, so it is its own stream.
public final class InventoryWatcher: @unchecked Sendable {
    public typealias Handler = @Sendable (_ checkoutPath: String) -> Void

    private let queue = DispatchQueue(label: "orchestrator.security.inventory-watcher")
    private let handler: Handler
    private let debounce: TimeInterval
    private var stream: FSEventStreamRef?
    private var roots: [String] = []
    /// FSEvents reports resolved paths (`/private/var/…` for `/var/…`), so
    /// each root is matched by its real path and reported as given.
    private var realRoots: [(real: String, root: String)] = []
    private var pending: [String: DispatchWorkItem] = [:]

    public init(debounce: TimeInterval = 2, handler: @escaping Handler) {
        self.debounce = debounce
        self.handler = handler
    }

    deinit { stopStream() }

    /// Replaces the watched roots (normalized, no trailing slash). An
    /// empty set stops the stream.
    public func watch(roots newRoots: [String]) {
        queue.sync {
            let normalized = Array(Set(newRoots.map(LockfileScanner.normalized))).sorted()
            guard normalized != roots else { return }
            stopStream()
            roots = normalized
            realRoots = roots.map { (Self.realPath($0), $0) }
            guard !roots.isEmpty else { return }
            startStream()
        }
    }

    public var watchedRoots: [String] { queue.sync { roots } }

    /// `realpath(3)`: unlike Foundation's symlink resolution it keeps the
    /// `/private` prefix FSEvents reports for `/var` and `/tmp`.
    static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The path filter, exposed for tests: a tracked file name, under one
    /// of the roots, with no skipped directory on the way. Returns the
    /// checkout root it belongs to (the deepest one, so a worktree nested
    /// in a project wins over the project).
    public static func checkoutRoot(forChangedPath path: String, roots: [String]) -> String? {
        let name = (path as NSString).lastPathComponent
        let candidates = roots.filter { path.hasPrefix($0 + "/") }.sorted { $0.count > $1.count }
        guard let root = candidates.first else { return nil }
        let relative = String(path.dropFirst(root.count + 1))
        // The mitigations file sits in a hidden directory the skips cover.
        if relative == MitigationsFile.relativePath { return root }
        guard LockfileKind.isTracked(fileName: name) else { return nil }
        if InventorySkips.skips(relativePath: relative) { return nil }
        if relative.split(separator: "/").count - 1 > LockfileScanner.maxDepth { return nil }
        return root
    }

    /// Feeds one batch of changed paths (what the FSEvents callback does;
    /// tests call it directly).
    func handle(paths: [String], mustRescan: Bool) {
        var hits = Set<String>()
        let reals = realRoots.map(\.real)
        for p in paths {
            if mustRescan {
                for r in realRoots where p.hasPrefix(r.real + "/") || p == r.real { hits.insert(r.root) }
            } else if let real = Self.checkoutRoot(forChangedPath: p, roots: reals),
                      let root = realRoots.first(where: { $0.real == real })?.root {
                hits.insert(root)
            } else if let root = Self.checkoutRoot(forChangedPath: p, roots: roots) {
                hits.insert(root)   // a path spelled as the root was given
            }
        }
        for root in hits { schedule(root) }
    }

    private func schedule(_ root: String) {
        pending[root]?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pending[root] = nil
            self.handler(root)
        }
        pending[root] = item
        queue.asyncAfter(deadline: .now() + debounce, execute: item)
    }

    private func startStream() {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let me = Unmanaged<InventoryWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            let rescan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
            var mustRescan = false
            for i in 0..<count where flags[i] & rescan != 0 { mustRescan = true }
            me.handle(paths: list, mustRescan: mustRescan)
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, realRoots.map(\.real) as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        ) else { return }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    private func stopStream() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        for (_, item) in pending { item.cancel() }
        pending = [:]
    }
}
