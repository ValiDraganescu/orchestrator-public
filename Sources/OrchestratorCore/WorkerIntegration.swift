import Foundation

/// What a manager agent (the `orc-delegate` skill) does with a worker's
/// worktree branch once it accepts the worker's result. Per project
/// (`RootProject.workerIntegration`), set in the branch bar's Project
/// Settings or through the `project_settings` MCP tool, read by the skill
/// at its Step 1.
public enum WorkerIntegration: String, CaseIterable, Sendable {
    /// The manager reports the worktree path and branch to the user, and
    /// merging is the user's call. The default.
    case handoff
    /// The manager merges each accepted worker branch into its own branch,
    /// in its own checkout, removes the worker's worktree and branch
    /// (`remove_worktree`), and runs the project's gates there.
    case mergeIntoManager = "merge-into-manager"

    /// What `state.json` stores: nil for the default.
    public var persisted: String? { self == .handoff ? nil : rawValue }

    /// An unknown or missing value reads as the default.
    public init(persisted: String?) {
        self = persisted.flatMap(WorkerIntegration.init(rawValue:)) ?? .handoff
    }

    public var title: String {
        switch self {
        case .handoff: return "Hand off to me"
        case .mergeIntoManager: return "Manager merges"
        }
    }

    public var summary: String {
        switch self {
        case .handoff:
            return "The manager tells you each worker's worktree and branch; merging is up to you."
        case .mergeIntoManager:
            return "The manager merges each accepted worker branch into its own branch, removes the worker's worktree and branch, and runs the project's checks in its own checkout."
        }
    }
}
