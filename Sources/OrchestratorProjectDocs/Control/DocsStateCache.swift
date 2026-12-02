import Foundation
import OrchestratorCore

/// The last known `DocsCheckout.State` of each project, readable from any
/// thread without git. Whoever learns a state sets it: `ProjectDocsStore`
/// (refresh, set up, migrate) and the `docs_*` handlers (`refresh`).
///
/// A ready state's folder is mirrored into Core's `AgentDocsFolders`, which is
/// what an agent launch reads (the docs block of the prompt, `--add-dir`).
public enum DocsStateCache {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var states: [UUID: DocsCheckout.State] = [:]

    public static func set(projectID: UUID, state: DocsCheckout.State) {
        lock.lock()
        states[projectID] = state
        lock.unlock()
        if case .ready(let docs) = state {
            AgentDocsFolders.set(projectID: projectID, path: docs.path)
        } else {
            AgentDocsFolders.set(projectID: projectID, path: nil)
        }
    }

    /// Nil until something set it in this run of the app.
    public static func state(projectID: UUID) -> DocsCheckout.State? {
        lock.lock(); defer { lock.unlock() }
        return states[projectID]
    }

    /// Asks git (off the caller's actor) and caches the answer.
    @discardableResult
    public static func refresh(projectID: UUID, mainCheckout: URL, checkout: DocsCheckout = DocsCheckout(),
                               settingsDirectory: URL? = nil) async -> DocsCheckout.State {
        let settings = DocsSettings.load(projectID: projectID, directory: settingsDirectory)
        let state = await checkout.state(mainCheckout: mainCheckout, folder: settings.folder)
        set(projectID: projectID, state: state)
        return state
    }
}
