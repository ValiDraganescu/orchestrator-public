import AppKit
import SwiftUI
import OrchestratorCore

/// The actions on one checkout: the right-click menu of the worktree picker
/// and its rows (`WorktreePicker`). These belong to the
/// worktree, not to an agent in it, so they work with no agent at all.
/// The main checkout gets only the non-destructive ones.
struct WorktreeMenuItems: View {
    @ObservedObject var root: RootProject
    let choice: WorktreeChoice
    /// Dismisses the popover the menu was opened from, if any. Sheets and
    /// alerts are raised after it closes.
    var close: () -> Void = {}
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore

    private var path: String {
        if case .worktree(let path) = choice.scope { return path }
        return root.cwd
    }

    private var target: WorktreeCleanupTarget? {
        guard case .worktree(let path) = choice.scope else { return nil }
        return WorktreeCleanupTarget(
            worktreePath: path,
            branch: choice.branch,
            rootPath: root.cwd
        )
    }

    var body: some View {
        Button("New Claude Here") { newClaude() }
        Menu("Open In") {
            Button("Finder") { OpenInEditors.openInFinder(path) }
            if let terminal = OpenInEditors.nativeTerminal() {
                Button(terminal.name) { OpenInEditors.open(path: path, with: terminal) }
            }
            let installed = OpenInEditors.installed()
            if !installed.isEmpty {
                Divider()
                ForEach(installed, id: \.bundleID) { editor in
                    Button(editor.name) { OpenInEditors.open(path: path, with: editor) }
                }
            }
        }
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(path, forType: .string)
        }
        if let target {
            Divider()
            Menu("Worktree Color") {
                let current = root.worktreeColor(forPath: path)
                ForEach(WorktreeColor.allCases, id: \.self) { color in
                    Button {
                        root.setWorktreeColor(color, forPath: path)
                        store.scheduleSave()
                    } label: {
                        if color == current {
                            Label(color.displayName, systemImage: "checkmark")
                        } else {
                            Text(color.displayName)
                        }
                    }
                }
            }
            Divider()
            Button("Merge & Cleanup Worktree\u{2026}") {
                afterClose { state.worktreeCleanupTarget = target }
            }
            .disabled(target.branch == nil)
            Button("Delete Without Merging\u{2026}", role: .destructive) {
                afterClose { deleteWithoutMerging(target) }
            }
            .disabled(target.branch == nil)
        }
    }

    /// A new Claude in this checkout, shown right away: a quick start with
    /// the last plain Claude configuration used, else the defaults.
    private func newClaude() {
        close()
        let config = AgentLaunchRecentsStore.shared.quickStart(.claude)
        let session: TerminalSession
        if case .worktree(let path) = choice.scope {
            session = TeamSpawner.spawn(.init(config, worktreePath: path, worktreeBranch: choice.branch),
                                        in: root, store: store)
        } else {
            session = TeamSpawner.spawn(.init(config), in: root, store: store)
        }
        state.worktreeScope = choice.scope
        state.selectTerminalSession(session.id)
    }

    private func deleteWithoutMerging(_ target: WorktreeCleanupTarget) {
        let sessions = root.sessions(inWorktree: target.worktreePath).count
        guard WorktreeActions.confirmDeleteWithoutMerging(target, sessions: sessions) else { return }
        WorktreeActions.deleteWithoutMerging(target, store: store, state: state) { failure in
            if let failure { WorktreeActions.reportFailure(failure.message) }
        }
    }

    /// Run `action` once the popover is gone: a sheet or modal alert
    /// raised while it's still closing gets dismissed with it.
    private func afterClose(_ action: @escaping @MainActor () -> Void) {
        close()
        DispatchQueue.main.async { MainActor.assumeIsolated { action() } }
    }
}
