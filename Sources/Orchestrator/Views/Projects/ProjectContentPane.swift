import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// The Projects tab's detail column: whatever the project's selection
/// routes to (terminal, run config, library item, treemap), with the
/// picked checkout's open file beside it (`FilesTerminalSplit`). Selection is read from
/// `AppState`'s per-project navigation, so returning to a project shows
/// exactly what it showed when you left. The Channel / Run Sessions pane
/// below a drag handle is a debugging surface: View → Debug Mode.
struct ProjectContentPane: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: ProjectWorkspaceUI
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var runConfigStore: RunConfigStore

    @AppStorage(DebugMode.key) private var debugMode = false
    @State private var infoHeight: CGFloat = 220
    /// Detail-pane total height, captured via a `.background`
    /// GeometryReader + preference instead of wrapping the pane in one:
    /// a wrapping `GeometryReader` re-instantiates its child subtree on
    /// every layout pass. Only consumed by `DragHandle.maxHeight`.
    @State private var detailPaneHeight: CGFloat = 1200

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                // No ground of its own: the window shows between the
                // glass bars and the content sheets.
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let action = workspace.lastAction {
                    ActionToast(text: action)
                        .padding(AppShellTokens.paddingL)
                        .transition(.opacity)
                }
            }
            if debugMode {
                DragHandle(height: $infoHeight, minHeight: 40, maxHeight: infoPaneMaxHeight)
                ProposedSidebarInfoPane(
                    infoMode: $workspace.infoMode,
                    runs: projectRuns,
                    focusedRunID: $workspace.focusedRunID,
                    selection: sidebarItem,
                    root: root,
                    projectPath: root.cwd,
                    onAction: { workspace.lastAction = $0 }
                )
                .frame(height: infoHeight)
                .background(AppShellTokens.panelBackground, in: Rectangle())
            }
        }
        // Measure the whole column, not a child whose height depends on
        // `infoHeight` — that three-way cycle froze the preference at 0 and
        // made the handle a one-way ratchet.
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: DetailPaneHeightKey.self, value: geo.size.height)
            }
        )
        .onPreferenceChange(DetailPaneHeightKey.self) { newHeight in
            // Ignore the transient 0 emitted before first layout settles.
            guard newHeight > 1 else { return }
            detailPaneHeight = newHeight
        }
        .onChange(of: workspace.lastAction) { _, value in
            guard value != nil else { return }
            ActionToast.scheduleDismiss(current: $workspace.lastAction)
        }
        // Async snapshot refresh of the filesystem-backed run configs on
        // project change / first appear — body reads stay constant-time.
        .onChange(of: root.id, initial: true) { _, _ in
            let path = root.cwd
            Task { @MainActor in await runConfigStore.refresh(forProjectPath: path) }
        }
    }

    /// Upper clamp for the info pane drag. Depends ONLY on the stable
    /// column height — never on `infoHeight`, which would ratchet. The 64pt
    /// reserve keeps the handle + content header on screen.
    private var infoPaneMaxHeight: CGFloat {
        max(120, detailPaneHeight - 64)
    }

    /// The selection in the shape the info pane expects.
    private var sidebarItem: SidebarItem {
        if let id = state.selectedSessionID { return .terminal(id.uuidString) }
        if let name = state.selectedRunConfigName { return .runConfig(name) }
        return .none
    }

    /// The picked checkout's open file splits the pane with the selection,
    /// in Workspace and Files mode alike; with no file open the selection
    /// fills it.
    private var content: some View {
        let tree = workspace.fileTree(for: WorktreeChoices.filesRoot(for: root, scope: state.worktreeScope))
        return OpenFileContent(tree: tree, root: root, docsPage: state.docsPageItem) { selectionColumn }
    }

    /// The project's agents, terminals and runs as tabs floating over the
    /// selection (a `safeAreaBar`: the terminal's sheet and scroll views run
    /// under it).
    private var selectionColumn: some View {
        selectionContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .top) { SessionTabsBar(root: root) }
    }

    @ViewBuilder
    private var selectionContent: some View {
        if let libraryItem = state.selectedLibraryItem {
            LibraryDetailRouter(selection: libraryItem, root: root)
        } else if state.treemapVisible {
            // The treemap replaces live content but not a library item —
            // picking a library item turns it off (`selectLibraryItem`).
            ProjectTreemapPane(root: root)
        } else if let name = state.selectedRunConfigName {
            RunDetailView(projectPath: root.cwd, checkout: state.runCheckout, configName: name)
        } else if let id = state.selectedSessionID, let session = findSession(id, in: root.children),
                  !session.isLibraryAgent, !isAgentOfAnotherCheckout(session) {
            TerminalDetail(session: session)
        } else {
            // Nothing selected, a selected session that has since gone away
            // (closed, cleaned up), or another checkout's agent. The stale id
            // stays in the record until the next selection — reads never
            // mutate (body-safe).
            CheckoutEmptyView(root: root, workspace: workspace)
        }
    }

    /// An agent shows only in its own checkout: picking a worktree with no
    /// agent shows that worktree's empty screen. Plain terminals aren't
    /// scoped (the Terminals list isn't narrowed).
    private func isAgentOfAnotherCheckout(_ session: TerminalSession) -> Bool {
        guard session.isClaudeTerminal else { return false }
        let choices = WorktreeChoices.choices(for: root)
        let scope = WorktreeChoices.resolved(state.worktreeScope, in: choices)
        let keys = WorktreeTeamGrouping.worktreeKeys(in: root)
        return !scope.includes(session, keys: keys, rootPath: root.cwd)
    }

    private var projectRuns: [RunSession] {
        store.runs.filter { $0.projectRoot == root.cwd }
    }

    private func findSession(_ id: UUID, in sessions: [TerminalSession]) -> TerminalSession? {
        for session in sessions {
            if session.id == id { return session }
            if let hit = findSession(id, in: session.children) { return hit }
        }
        return nil
    }

}

/// The docs page or the tree's open file split with `fallback` (the
/// selection), else `fallback` alone. A docs page shows over the open file;
/// opening a file closes it. Observes the tree so opening / closing a file
/// re-renders.
private struct OpenFileContent<Fallback: View>: View {
    @ObservedObject var tree: FileTreeModel
    let root: RootProject
    let docsPage: LibrarySelection?
    @ViewBuilder let fallback: () -> Fallback
    @EnvironmentObject private var state: AppState

    var body: some View {
        Group {
            if let docsPage {
                FilesTerminalSplit(leftName: DocsSidePage.name(docsPage), left: { _ in
                    DocsSidePage(item: docsPage, root: root, onClose: { state.closeDocsPage() })
                }, selection: fallback)
            } else if let path = tree.selectedPath, Self.isFile(path) {
                FilesTerminalSplit(leftName: (path as NSString).lastPathComponent, left: { closesOnEscape in
                    FileViewer(path: path, closesOnEscape: closesOnEscape, jump: tree.editorJump,
                               showsChanges: Binding(get: { tree.diffPath == path }, set: { tree.diffPath = $0 ? path : nil }),
                               navigation: tree.codeNavigation, intelligence: tree.codeIntelligence,
                               onDismiss: { tree.selectedPath = nil })
                }, selection: fallback)
                .environment(\.followAudioTrack) { from, to in
                    if tree.selectedPath == from { tree.selectedPath = to }
                }
            } else {
                fallback()
            }
        }
        .onChange(of: tree.selectedPath) { _, path in
            if let path, Self.isFile(path) { state.closeDocsPage() }
        }
    }

    /// Only files open in the viewer; a folder selection just highlights
    /// the row.
    private static func isFile(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
    }
}

private struct DetailPaneHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
