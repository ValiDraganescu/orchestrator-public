import Foundation

/// Mirrors a Grok agent's `/rename` into the sidebar, like
/// `ClaudeTitleWatcher` does for Claude. Grok keeps the title in the
/// session's `summary.json` (`generated_title` + `title_is_manual`), which
/// it rewrites as a whole, so this polls every 3s off-main instead of
/// tailing a file. Only manual titles count — Grok's auto-titles would
/// otherwise overwrite every sidebar name.
@MainActor
final class GrokTitlePoller {
    var onTitle: ((UUID, String) -> Void)?

    private weak var store: TerminalStore?
    private var watched: Set<UUID> = []
    private var summaryPaths: [UUID: String] = [:]
    private var lastDelivered: [UUID: String] = [:]
    private var timer: Timer?
    private var polling = false

    init(store: TerminalStore) {
        self.store = store
    }

    func watch(_ session: TerminalSession) {
        watched.insert(session.id)
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func unwatch(_ id: UUID) {
        watched.remove(id)
        summaryPaths[id] = nil
        lastDelivered[id] = nil
        if watched.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    private func tick() {
        guard !polling, let store else { return }
        var jobs: [(UUID, String?, String, String?)] = []
        for id in watched {
            guard let s = store.findSession(id), s.engine == .grok, s.isRunning,
                  let sessionID = s.claudeSessionID else { continue }
            jobs.append((id, s.grokHome, sessionID, summaryPaths[id]))
        }
        guard !jobs.isEmpty else { return }
        polling = true
        Task.detached(priority: .utility) {
            var found: [(UUID, String, String?)] = []
            for (id, home, sessionID, cached) in jobs {
                let path = cached ?? GrokHome.sessionDir(grokHome: home, sessionID: sessionID)
                    .map { ($0 as NSString).appendingPathComponent("summary.json") }
                guard let path else { continue }
                let title = FileManager.default.contents(atPath: path).flatMap(GrokHome.manualTitle(summaryJSON:))
                found.append((id, path, title))
            }
            let result = found
            await MainActor.run { [weak self] in self?.apply(result) }
        }
    }

    private func apply(_ found: [(UUID, String, String?)]) {
        polling = false
        for (id, path, title) in found where watched.contains(id) {
            summaryPaths[id] = path
            guard let title, lastDelivered[id] != title else { continue }
            lastDelivered[id] = title
            onTitle?(id, title)
        }
    }
}
