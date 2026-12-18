import Foundation
import OrchestratorCore

/// File changes over a set of checkout roots, firing `onChange(checkoutPath)`
/// when a tracked file name (lockfile, manifest, Dockerfile, compose file)
/// changes anywhere under a root outside the skipped directories,
/// debounced (2 s by default) per checkout. One `CheckoutWatcher`
/// subscription per root (Core): nothing git ignores is watched, the files
/// right inside a spine folder are followed only when their name is
/// tracked, and a checkout the Projects tab also shows shares its stream.
/// Events are filtered and delivered on a private serial queue, never on
/// main; the callback hops to its own actor.
public final class InventoryWatcher: @unchecked Sendable {
    public typealias Handler = @Sendable (_ checkoutPath: String) -> Void

    private let queue = DispatchQueue(label: "orchestrator.security.inventory-watcher")
    private let handler: Handler
    private let debounce: TimeInterval
    private var roots: [String] = []
    /// FSEvents reports resolved paths (`/private/var/…` for `/var/…`), so
    /// each root is matched by its real path and reported as given.
    private var realRoots: [(real: String, root: String)] = []
    private var tokens: [String: CheckoutWatchToken] = [:]
    private var pending: [String: DispatchWorkItem] = [:]

    public init(debounce: TimeInterval = 2, handler: @escaping Handler) {
        self.debounce = debounce
        self.handler = handler
    }

    deinit {
        for token in tokens.values { token.cancel() }
    }

    /// Replaces the watched roots (normalized, no trailing slash). An
    /// empty set stops watching. Subscribing and cancelling only queue
    /// work in `CheckoutWatcher`: nothing here waits on `fseventsd`.
    public func watch(roots newRoots: [String]) {
        queue.sync {
            let normalized = Array(Set(newRoots.map(LockfileScanner.normalized))).sorted()
            guard normalized != roots else { return }
            roots = normalized
            realRoots = roots.map { (Self.realPath($0), $0) }
            let wanted = Set(roots)
            for (root, token) in tokens where !wanted.contains(root) {
                token.cancel()
                tokens[root] = nil
                pending[root]?.cancel()
                pending[root] = nil
            }
            let interest = WatchInterest(spineFiles: .named { name in
                LockfileKind.isTracked(fileName: name) || name == MitigationsFile.fileName
            })
            for root in roots where tokens[root] == nil {
                tokens[root] = CheckoutWatcher.shared.watch(root, interest: interest, queue: queue) { [weak self] batch in
                    guard let self else { return }
                    if batch.rescan { self.schedule(root) }
                    self.handle(paths: batch.changes.map(\.path), mustRescan: false)
                }
            }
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
}
