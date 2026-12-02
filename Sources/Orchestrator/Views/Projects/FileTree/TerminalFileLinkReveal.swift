import AppKit
import OrchestratorCore
import OrchestratorSyntax

/// ⌘-click on a file a terminal names (`src/foo.ts:19`, what Claude Code
/// prints when it cites a file): the file opens in the viewer at that line
/// and is selected in the project's file tree, like Search Everywhere's
/// "Select Opened File". The window showing the terminal does it (else the
/// last active one); it switches to the terminal's project on the Projects
/// tab, and to the checkout holding the file when the picked one doesn't.
@MainActor
enum TerminalFileLinkReveal {
    static func install(on store: TerminalStore) {
        store.fileLinkHandler = { [weak store] session, path, line in
            guard let store else { return false }
            return reveal(path, line: line, from: session, store: store)
        }
    }

    static func reveal(_ path: String, line: Int, from session: TerminalSession, store: TerminalStore) -> Bool {
        let windows = WindowStates.shared.all
        let terminalWindow = session.view?.window
        guard let root = store.findRoot(session.projectID),
              let state = windows.first(where: { terminalWindow != nil && WindowStates.shared.window(for: $0) === terminalWindow }) ?? windows.first
        else { return false }

        if state.currentTab != .projects { state.currentTab = .projects }
        if state.selectedRootID != root.id { state.selectRoot(root.id, store: store) }

        // The checkout the Files sidebar browses; when the file is in
        // another of the project's checkouts (an agent's worktree), pick it.
        var checkout = WorktreeChoices.filesRoot(for: root, scope: state.worktreeScope)
        if !path.hasPrefix(checkout + "/") {
            let owner = WorktreeChoices.choices(for: root)
                .map { ($0.scope, WorktreeChoices.filesRoot(for: root, scope: $0.scope)) }
                .filter { path.hasPrefix($0.1 + "/") }
                .max { $0.1.count < $1.1.count }
            if let owner {
                state.worktreeScope = owner.0
                checkout = owner.1
            }
        }

        state.filesView = .tree
        if state.collapsedContentPane == .files { state.collapsedContentPane = nil }
        state.workspace(for: root).fileTree(for: checkout).show(EditorJump(path: path, line: line))
        return true
    }
}
