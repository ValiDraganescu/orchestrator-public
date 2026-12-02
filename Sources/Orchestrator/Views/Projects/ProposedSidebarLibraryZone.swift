import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorCore
import OrchestratorSecurity
import OrchestratorDatabases
import OrchestratorProjectDocs
import OrchestratorShared

// MARK: - Library zone (Features, Knowledge, Issues, Project tree, System Prompt, Security, Databases)

/// Selection is owned by `AppState.selectedLibraryItem` — it is
/// mutually exclusive with terminal selection, so clicking a library
/// row clears any terminal selection and vice versa (`selectLibraryItem`
/// / `selectTerminalSession` enforce this).
///
/// **Agents (`.claude/agents/<name>.md`), Skills
/// (`.claude/skills/<name>/SKILL.md`), and Handoffs
/// (`.orchestrator/handoffs/<file>.md`) are deliberately NOT surfaced
/// as sidebar sections.** Browse them via the file-tree sidebar
/// instead — the V2 file-tree exposes the underlying `.md` files for
/// inline edit, and surfacing them twice in the sidebar was redundant
/// ceremony.
struct ProposedSidebarLibraryZone: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var security: SecurityStore
    @EnvironmentObject private var terminals: TerminalStore
    @EnvironmentObject private var databases: DatabaseExplorerStore
    /// Whether the project's profile names a `tree` module (cached; nothing is read here).
    @EnvironmentObject private var trees: ProjectTreeStore
    /// The project, for the Security badge (its open findings).
    var projectID: UUID? = nil

    let projectPath: String
    let searchQuery: String
    let onAction: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingXS) {
            // The project docs live on a git branch: git projects only.
            if showsProjectDocs {
                ForEach(ProjectDocsPage.allCases, id: \.self) { page in
                    if matches(page.title), page != .tree || showsProjectTree { projectDocsRow(page) }
                }
            }
            if matches("System Prompt") {
                systemPromptRow
            }
            if matches("Security") {
                securityRow
            }
            if matches("Databases") {
                databasesRow
            }
        }
        .background {
            if showsProjectDocs, let projectID { ProjectTreeProbe(projectID: projectID) }
        }
    }

    // MARK: - Project docs (Features, Knowledge, Issues, Project tree)

    /// `RootProject.isGitRepo` is a cached flag (no subprocess here).
    private var showsProjectDocs: Bool {
        projectID.flatMap { terminals.findRoot($0) }?.isGitRepo ?? false
    }

    /// The Project tree is listed only when the profile names its module.
    private var showsProjectTree: Bool {
        projectID.map(trees.hasModule) ?? false
    }

    private func projectDocsRow(_ page: ProjectDocsPage) -> some View {
        let item = ProjectDocsLinks.libraryItem(page, projectPath: projectPath)
        let icon: String = {
            switch page {
            case .features: return "square.stack.3d.up"
            case .knowledge: return "book.closed"
            case .issues: return "exclamationmark.circle"
            case .tree: return "list.bullet.indent"
            }
        }()
        return SidebarRow(
            id: page.rawValue,
            isSelected: isSelected(item),
            label: page.title,
            icon: .symbol(icon),
            tint: .secondary,
            onTap: { state.selectLibraryItem(item) }
        )
    }

    // MARK: - Singleton rows

    private var systemPromptRow: some View {
        let item: LibrarySelection = .systemPrompt(projectPath: projectPath)
        let hasFile = FileManager.default.fileExists(
            atPath: PromptExtension.path(projectRoot: projectPath)
        )
        return SidebarRow(
            id: "systemPrompt",
            isSelected: isSelected(item),
            label: "System Prompt",
            icon: .symbol("text.alignleft"),
            statusDot: hasFile ? AppShellTokens.successDot : nil,
            tint: .secondary,
            onTap: { state.selectLibraryItem(item) },
            contextMenu: {
                Button("Reveal in Finder") {
                    let url = URL(fileURLWithPath: PromptExtension.path(projectRoot: projectPath))
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                if hasFile {
                    Divider()
                    Button("Delete File", role: .destructive) {
                        try? PromptExtension.delete(projectRoot: projectPath)
                    }
                }
            }
        )
    }

    /// CVE Watch's page for the project; the badge is the worst open
    /// finding (`KEV`, else the count coloured by severity).
    private var securityRow: some View {
        let item: LibrarySelection = .security(projectPath: projectPath)
        let summary = projectID.flatMap { security.projectSummaries[$0] } ?? .empty
        return SidebarRow(
            id: "security",
            isSelected: isSelected(item),
            label: "Security",
            icon: .symbol("shield"),
            tint: .secondary,
            onTap: { state.selectLibraryItem(item) },
            trailing: { SecurityBadgePill(summary: summary) },
            contextMenu: {
                Button("Rescan") {
                    if let projectID, let root = terminals.findRoot(projectID) {
                        Task {
                            for checkout in [root.cwd] + root.linkedWorktrees.map(\.path) {
                                await security.rescan(projectID: projectID, checkout: checkout)
                            }
                        }
                    }
                }
            }
        )
    }

    /// Library ▸ Databases; the badge counts what waits for the operator
    /// (open Inbox items and write approvals).
    private var databasesRow: some View {
        let item: LibrarySelection = .databases(projectPath: projectPath)
        let waiting = projectID.map { (databases.inbox[$0]?.count ?? 0) + (databases.pendingApprovals[$0]?.count ?? 0) } ?? 0
        return SidebarRow(
            id: "databases",
            isSelected: isSelected(item),
            label: "Databases",
            icon: .symbol("cylinder.split.1x2"),
            tint: .secondary,
            onTap: { state.selectLibraryItem(item) },
            trailing: {
                if waiting > 0 {
                    Text("\(waiting)")
                        .scaledFont(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .background(Capsule().fill(Color.orange.asText))
                }
            }
        )
    }

    // MARK: - Helpers

    private func isSelected(_ item: LibrarySelection) -> Bool {
        state.selectedLibraryItem == item || state.docsPageItem == item
    }

    private func matches(_ text: String) -> Bool {
        searchQuery.isEmpty || text.localizedCaseInsensitiveContains(searchQuery)
    }
}
