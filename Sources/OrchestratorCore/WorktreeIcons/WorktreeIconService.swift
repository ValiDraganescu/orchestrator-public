import Combine
import Foundation

/// Which icon each worktree shows, and the queue that gets one from
/// Claude for a worktree that has none yet. One Claude run at a time, so
/// a second similar worktree sees the icon drawn for the first.
///
/// Views read `iconID(forPath:)` (body-safe: a dictionary read) and ask
/// for icons from `.task`, never from `body`.
@MainActor
public final class WorktreeIconService: ObservableObject {
    public static let shared = WorktreeIconService()

    /// Normalized worktree path → icon id, for every worktree shown so far.
    @Published public private(set) var iconIDs: [String: String] = [:]

    public let library: WorktreeIconLibrary
    private let design: (String, String?, [WorktreeIcon]) async -> WorktreeIconDesigner.Decision?
    private var queue: [(path: String, name: String, branch: String?)] = []
    private var queued: Set<String> = []
    /// Paths whose run failed this launch: not retried until relaunch.
    private var failed: Set<String> = []
    private var running = false
    private var pruned = false

    public init(library: WorktreeIconLibrary = WorktreeIconLibrary(),
                design: @escaping (String, String?, [WorktreeIcon]) async -> WorktreeIconDesigner.Decision? = {
                    await WorktreeIconDesigner.design(name: $0, branch: $1, catalog: $2)
                }) {
        self.library = library
        self.design = design
    }

    public func iconID(forPath path: String) -> String? { iconIDs[path] }

    public func icon(forPath path: String) -> WorktreeIcon? { iconIDs[path].flatMap(library.icon(id:)) }

    public func svgPath(for id: String) -> String { library.svgPath(for: id) }

    /// The worktree at `path` is on screen: show its icon, or queue one.
    public func request(path: String, name: String, branch: String?) {
        if !pruned {
            pruned = true
            library.pruneExpired()
        }
        if let icon = library.assignedIcon(forPath: path) {
            library.touch(icon.id)
            if iconIDs[path] != icon.id { iconIDs[path] = icon.id }
            return
        }
        guard !queued.contains(path), !failed.contains(path) else { return }
        queued.insert(path)
        queue.append((path, name, branch))
        drain()
    }

    /// Resolves once the queue is empty (tests).
    public func idle() async {
        while running || !queue.isEmpty { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    private func drain() {
        guard !running, !queue.isEmpty else { return }
        running = true
        let job = queue.removeFirst()
        Task { @MainActor in
            await self.resolve(job.path, name: job.name, branch: job.branch)
            self.queued.remove(job.path)
            self.running = false
            self.drain()
        }
    }

    private func resolve(_ path: String, name: String, branch: String?) async {
        // Another request may have assigned it while this one queued.
        if let icon = library.assignedIcon(forPath: path) {
            iconIDs[path] = icon.id
            return
        }
        let catalog = library.icons
        let started = Date()
        let decision = await design(name, branch, catalog)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        switch decision {
        case .reuse(let id, let reason):
            library.reuse(id, name: name, path: path)
            library.log(.init(event: .reused, worktree: name, branch: branch, iconID: id,
                              catalogSize: catalog.count, durationMs: ms, detail: reason))
            iconIDs[path] = id
        case .new(let svg, let description, let keywords):
            do {
                let icon = try library.add(svg: svg, description: description, keywords: keywords,
                                           name: name, path: path)
                library.log(.init(event: .generated, worktree: name, branch: branch, iconID: icon.id,
                                  catalogSize: catalog.count, durationMs: ms, detail: description))
                iconIDs[path] = icon.id
            } catch {
                fail(path, name: name, branch: branch, catalog: catalog.count, ms: ms, "cannot save: \(error)")
            }
        case nil:
            fail(path, name: name, branch: branch, catalog: catalog.count, ms: ms, "no usable reply from claude")
        }
    }

    private func fail(_ path: String, name: String, branch: String?, catalog: Int, ms: Int, _ detail: String) {
        failed.insert(path)
        library.log(.init(event: .failed, worktree: name, branch: branch, catalogSize: catalog,
                          durationMs: ms, detail: detail))
    }
}
