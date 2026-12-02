import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// Projects tab's detail column: the current project's content pane
/// (`ProjectContentPane`) plus the sheets hoisted for the whole tab.
/// The sidebar (`ProjectsSidebar`) selects; this shows the selection.
struct ProjectsDetail: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore

    var body: some View {
        PerfLog.render("ProjectsDetail")
        return Group {
            if let root = currentRoot {
                ProjectContentPane(root: root, workspace: state.workspace(for: root))
                    .id(root.id)
            } else {
                EmptyState(
                    icon: "folder",
                    iconSize: 48,
                    iconColor: Color.secondary.opacity(0.5),
                    title: store.roots.isEmpty ? "No projects open" : "Select a project",
                    message: store.roots.isEmpty
                        ? "Add a project from the sidebar to get started."
                        : nil
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Sheet hoisting — attach `.sheet(item:)` to a stable parent so
        // the sheet presenter doesn't churn on row re-renders. See
        // CLAUDE.md → "Sheet hoisting".
        .sheet(item: $state.runConfigEditTarget) { target in
            RunConfigEditSheet(target: target) {
                state.runConfigEditTarget = nil
            }
        }
        .sheet(item: $state.worktreeSpawnTarget) { root in
            WorktreeSpawnSheet(root: root, launch: state.worktreeSpawnLaunch) {
                state.worktreeSpawnTarget = nil
                state.worktreeSpawnLaunch = nil
            }
        }
        .sheet(item: $state.newAgentTarget) { target in
            NewAgentSheet(target: target) {
                state.newAgentTarget = nil
            }
        }
        .sheet(item: $state.envSetsTarget) { root in
            EnvSetsSheet(root: root) {
                state.envSetsTarget = nil
            }
        }
        .sheet(item: $state.worktreeCleanupTarget) { target in
            WorktreeCleanupSheet(target: target) {
                state.worktreeCleanupTarget = nil
            }
        }
    }

    /// The project `AppState` shows (not `store.selection`, the legacy
    /// sidebar selection model).
    private var currentRoot: RootProject? {
        guard let id = state.selectedRootID else { return nil }
        return store.findRoot(id)
    }
}
