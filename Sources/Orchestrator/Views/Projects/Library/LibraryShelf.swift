import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// The Library (Features, Knowledge, Issues, System Prompt, Security, Databases) as a short
/// collapsible shelf pinned to the bottom of the sidebar, under the files.
struct LibraryShelf: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: ProjectWorkspaceUI

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                workspace.libraryExpanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: workspace.libraryExpanded ? "chevron.down" : "chevron.right")
                        .scaledFont(.system(size: 8, weight: .bold))
                    Text("LIBRARY")
                        .scaledFont(.system(size: 9, weight: .semibold))
                        .tracking(0.8)
                    Spacer()
                }
                .foregroundStyle(AppShellTokens.tertiaryInk)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if workspace.libraryExpanded {
                ProposedSidebarLibraryZone(
                    projectID: root.id,
                    projectPath: root.cwd,
                    searchQuery: "",
                    onAction: { workspace.lastAction = $0 }
                )
            }
        }
        .padding(.vertical, AppShellTokens.paddingS)
    }
}
