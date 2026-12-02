import SwiftUI
import OrchestratorCore

/// A project's actions: star, rename, Open In, Claude/Grok profile, env set,
/// re-initialize, close. One list for every place that offers them: the
/// toolbar picker's right-click menu, each row of the picker popover, and
/// the menu bar's Project menu (`CurrentProjectMenuItems`).
struct ProjectActionsMenuItems: View {
    @ObservedObject var root: RootProject
    @ObservedObject var state: AppState
    @ObservedObject var store: TerminalStore

    var body: some View {
        Button(store.isStarred(root.id) ? "Unstar" : "Star") {
            store.setStarred(root.id, !store.isStarred(root.id))
        }
        Divider()
        // Inline rename lives on the toolbar picker, which only shows the
        // current project.
        if state.selectedRootID == root.id {
            Button("Rename\u{2026}") { RootRename.beginRename(root) }
        }
        if root.customTitle != nil {
            Button("Reset Name") {
                root.setCustomTitle(nil)
                store.notifyChanged()
                store.scheduleSave()
            }
        }
        Divider()
        Menu("Open In") {
            Button("Finder") { OpenInEditors.openInFinder(root.cwd) }
            if let terminal = OpenInEditors.nativeTerminal() {
                Button(terminal.name) { OpenInEditors.open(path: root.cwd, with: terminal) }
            }
            let installed = OpenInEditors.installed()
            if !installed.isEmpty {
                Divider()
                ForEach(installed, id: \.bundleID) { editor in
                    Button(editor.name) { OpenInEditors.open(path: root.cwd, with: editor) }
                }
            }
        }
        Divider()
        ClaudeProfileMenu(root: root)
        GrokProfileMenu(root: root)
        ProjectEnvSetMenu(root: root, state: state)
        Divider()
        Button("Re-initialize Project") { ProjectActions.reinitialize(root) }
        Button("Force Re-initialize Project\u{2026}") { ProjectActions.forceReinitialize(root) }
        Divider()
        Button("Close Project", role: .destructive) { ProjectActions.close(root, state: state, store: store) }
    }
}

/// The menu bar's Project menu: the current project's actions, so they're
/// reachable without the toolbar's right-click.
struct CurrentProjectMenuItems: View {
    @ObservedObject var state: AppState
    @ObservedObject var store: TerminalStore

    var body: some View {
        if let id = state.selectedRootID, let root = store.findRoot(id) {
            ProjectActionsMenuItems(root: root, state: state, store: store)
                .environmentObject(store)
        } else {
            Button("No Project Open") {}.disabled(true)
        }
    }
}
