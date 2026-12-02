import Foundation

/// Every worktree's `CodeWorkspace`, one per real path, app-wide: the file
/// viewer of a project, a pull request's review tree and the worktree
/// picker all share it. Idle ones are put away: servers stop after 15
/// minutes with no open document and no view showing the worktree; the
/// index leaves memory after an hour (its disk cache stays).
@MainActor
public final class CodeWorkspaces {
    public static let shared = CodeWorkspaces()

    private var workspaces: [String: CodeWorkspace] = [:]
    private var sweeper: Timer?

    static let serversIdle: TimeInterval = 15 * 60
    static let indexIdle: TimeInterval = 60 * 60

    /// The worktree's workspace, made on first use. `root` is any spelling
    /// of the checkout's path (symlinks resolved).
    public func workspace(for root: String) -> CodeWorkspace {
        let key = Self.normalized(root)
        if let workspace = workspaces[key] { return workspace }
        let workspace = CodeWorkspace(root: key)
        workspaces[key] = workspace
        startSweeping()
        return workspace
    }

    /// The workspace when one exists, without making it.
    public func existing(for root: String) -> CodeWorkspace? {
        workspaces[Self.normalized(root)]
    }

    /// A worktree was removed: stop everything it ran.
    public func forget(_ root: String) {
        let key = Self.normalized(root)
        workspaces[key]?.shutDown()
        workspaces[key] = nil
        // Its index cache describes files that are gone.
        try? FileManager.default.removeItem(atPath: CodeIntelPaths.indexes + "/" + CodeIntelPaths.key(for: key) + ".plist")
    }

    private func startSweeping() {
        guard sweeper == nil else { return }
        sweeper = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweep() }
        }
    }

    private func sweep() {
        for (key, workspace) in workspaces where !workspace.hasOpenDocuments {
            let idle = -workspace.lastUsed.timeIntervalSinceNow
            if idle > Self.indexIdle {
                workspace.shutDown()
                workspaces[key] = nil
            } else if idle > Self.serversIdle, !workspace.servers.isEmpty {
                workspace.putServersAway()
            }
        }
    }

    static func normalized(_ path: String) -> String {
        var trimmed = path
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let resolved = realpath(trimmed, nil) else { return trimmed }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
