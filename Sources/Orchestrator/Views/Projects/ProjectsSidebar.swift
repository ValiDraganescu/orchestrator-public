import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// Sidebar for the **Projects** tab — the only sidebar: the current
/// project's workspace (`ProjectWorkspaceSidebar`). The project picker sits
/// in the toolbar (`ProjectsToolbar`), the checkout in the sidebar's
/// `WorktreePicker`; there is no second column.
///
/// Everything shown is the current project's own state (`AppState`
/// navigation + `ProjectWorkspaceUI`), so switching project and back
/// lands exactly where you were.
struct ProjectsSidebar: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore

    var body: some View {
        if let id = state.selectedRootID, let root = store.findRoot(id) {
            ProjectWorkspaceSidebar(root: root, workspace: state.workspace(for: root))
            // A fresh subtree per project: no row/@State identity leaks
            // from one project into another.
            .id(root.id)
        } else {
            emptyState
        }
    }

    private var emptyState: some View {
        VStack(spacing: AppShellTokens.paddingM) {
            Spacer()
            Image(systemName: "folder.badge.plus")
                .scaledFont(.system(size: 36))
                .foregroundStyle(Color.secondary.opacity(0.5))
            Text(store.roots.isEmpty ? "No projects yet" : "No project selected")
                .scaledFont(.system(size: 13, weight: .semibold))
            Text("Pick a folder to open a project.")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .multilineTextAlignment(.center)
            Button {
                ProjectOpener.pickAndAddRoot(state: state, store: store)
            } label: {
                Label("Add Project\u{2026}", systemImage: "plus")
                    .padding(.horizontal, AppShellTokens.paddingM)
                    .padding(.vertical, AppShellTokens.paddingXS)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            if let first = store.orderedRoots.first {
                Button("Open \(first.displayTitle)") { state.selectRoot(first.id, store: store) }
                    .buttonStyle(.link)
                    .scaledFont(.system(size: 11))
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, AppShellTokens.paddingL)
    }
}
