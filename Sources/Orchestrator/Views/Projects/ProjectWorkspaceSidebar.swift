import SwiftUI
import OrchestratorUI
import OrchestratorCore
import OrchestratorCodeIntel

/// The Projects sidebar: the worktree picker, the picked checkout's files,
/// the Library shelf and the status footers. Agents, terminals and runs are
/// tabs over the content (`SessionTabsBar`). All state is the project's own
/// (`AppState` navigation + `ProjectWorkspaceUI`), so it comes back
/// unchanged after a project switch.
struct ProjectWorkspaceSidebar: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: ProjectWorkspaceUI
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore

    @State private var mcpRefreshing = false
    /// Watches the local HTTPS reverse proxy (Caddy). When a project maps
    /// `*.localhost` subdomains but the proxy on :443 is down, the footer
    /// surfaces a one-click "Start" button. See `LocalProxyMonitor`.
    @StateObject private var localProxy = LocalProxyMonitor()

    var body: some View {
        VStack(spacing: 0) {
            if root.isGitRepo {
                WorktreePicker(root: root)
                    .padding(.horizontal, 10)
                    .padding(.bottom, AppShellTokens.paddingS)
            }
            filesZone
            Divider()
            LibraryShelf(root: root, workspace: workspace)
            // Footers are platters inside the glass sidebar, no rule.
            CodeIntelFooter(workspace: CodeWorkspaces.shared.workspace(for: WorktreeChoices.filesRoot(for: root, scope: state.worktreeScope)))
            proxyStatusFooter
            mcpStatusFooter
                .padding(.bottom, AppShellTokens.paddingXS)
        }
        .onAppear { localProxy.start() }
        .onDisappear { localProxy.stop() }
    }

    /// The picked checkout's files. The branch bar switches the main
    /// checkout's branch; a worktree's branch is fixed and named by the
    /// worktree picker.
    @ViewBuilder
    private var filesZone: some View {
        let path = WorktreeChoices.filesRoot(for: root, scope: state.worktreeScope)
        VStack(spacing: 0) {
            if path == root.cwd {
                BranchBar(root: root)
            }
            let changes = workspace.gitChanges(for: path)
            let tree = workspace.fileTree(for: path)
            FilesViewBar(view: Binding(get: { state.filesView }, set: { state.filesView = $0 }), changes: changes)
            Group {
                switch state.filesView {
                case .tree: FileTreeView(model: tree, changes: changes)
                case .changes: GitChangesView(changes: changes, tree: tree)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // The picked checkout is indexed (once, then kept current).
        .task(id: path) { CodeWorkspaces.shared.workspace(for: path).activate() }
    }

    /// Local HTTPS proxy health strip. Renders ONLY when the proxy is
    /// needed but down: the project has `*.localhost` subdomains mapped,
    /// yet nothing listens on :443. "Start" loads the system LaunchDaemon —
    /// sudo is answered in a spawned terminal, after which
    /// `KeepAlive`/`RunAtLoad` keep Caddy up across reboots.
    @ViewBuilder private var proxyStatusFooter: some View {
        if localProxy.status == .stopped, LocalProxyMonitor.launchDaemonPlistExists() {
            StatusFooter(
                dotColor: AppShellTokens.warningDot,
                label: "Local proxy stopped",
                detail: "*.localhost down"
            ) {
                Button("Start") {
                    localProxy.startViaTerminal(store: store)
                    workspace.lastAction = "Starting local HTTPS proxy\u{2026}"
                }
                .scaledFont(.system(size: 11, weight: .semibold))
                .buttonStyle(.plain)
                .foregroundStyle(AppShellTokens.warningDot)
                .help("Load the Caddy LaunchDaemon (you'll answer a sudo prompt in a spawned terminal). Keeps running across reboots.")
            }
        }
    }

    private var mcpStatusFooter: some View {
        StatusFooter(
            dotColor: AppShellTokens.successDot,
            label: "MCP online",
            detail: "0ms"
        ) {
            IconButton(symbol: "doc.text.magnifyingglass", help: "Open MCP logs") {
                workspace.lastAction = "Open MCP logs"
            }
            RefreshButton(isRefreshing: mcpRefreshing, help: "Re-probe") {
                mcpRefreshing = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    mcpRefreshing = false
                }
                workspace.lastAction = "Re-probe MCP"
            }
        }
    }
}
