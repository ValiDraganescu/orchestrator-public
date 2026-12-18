import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// The Projects tab's detail column: whatever the project's selection
/// routes to (terminal, run config), with the ribbon and its tool window (`ToolWindows/`) and the
/// picked checkout's open file left of the selection, inside its place
/// (`OpenFileSplit`). Selection is read from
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

    private var content: some View { selectionColumn }

    /// The picked checkout's file tree: its open file splits the selection
    /// (`OpenFileSplit`), under the tab bar and left of the ribbon, so
    /// opening a file never moves either.
    private var openFiles: FileTreeModel {
        workspace.fileTree(for: WorktreeChoices.filesRoot(for: root, scope: state.worktreeScope))
    }

    /// The project's agents, terminals and runs as tabs floating over the
    /// selection (a `safeAreaBar`: the terminal's sheet and scroll views run
    /// under it).
    private var selectionColumn: some View {
        selectionContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .top) { SessionTabsBar(root: root) }
    }

    /// Every selection has the tool window ribbon at its right, and the open
    /// tool window (Issues, a project page, the treemap) between them
    /// (`ToolWindows/CLAUDE.md`): a terminal on its own sheet
    /// (`TerminalDetail` → `ToolWindowArea`), everything else here.
    @ViewBuilder
    private var selectionContent: some View {
        if let name = state.selectedRunConfigName {
            withRibbon { RunDetailView(projectPath: root.cwd, checkout: state.runCheckout, configName: name) }
        } else if let id = state.selectedSessionID, let session = findSession(id, in: root.children),
                  !session.isLibraryAgent, !isAgentOfAnotherCheckout(session) {
            if session.isExternal {
                withRibbon { TerminalDetail(session: session) }
            } else {
                TerminalDetail(session: session, openFiles: openFiles)
            }
        } else {
            // Nothing selected, a selected session that has since gone away
            // (closed, cleaned up), or another checkout's agent. The stale id
            // stays in the record until the next selection — reads never
            // mutate (body-safe).
            withRibbon { CheckoutEmptyView(root: root, workspace: workspace) }
        }
    }

    /// `content` with the ribbon and the open tool window at its right,
    /// below the session tab bar; the panel on a sheet of its own. The open
    /// file, if any, splits `content`.
    private func withRibbon<Content: View>(@ViewBuilder _ content: @escaping () -> Content) -> some View {
        let files = openFiles
        return ToolWindowArea(agent: nil, onSheet: false) {
            OpenFileSplit(tree: files, selection: content)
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

private struct DetailPaneHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
