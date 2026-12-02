import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorProjectDocs

/// Dispatches a `LibrarySelection` to the matching detail view. Sits on
/// `ProjectContentPane` so the sidebar's library rows
/// resolve to a real editor for System Prompt / Security.
/// Subagents, Slash Commands, and Handoffs are no longer routed here —
/// the file-tree sidebar surfaces those `.md` files directly.
struct LibraryDetailRouter: View {
    let selection: LibrarySelection
    /// The project, for items that follow its picked checkout (Security).
    let root: RootProject
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var terminals: TerminalStore

    var body: some View {
        switch selection {
        case .systemPrompt(let projectPath):
            SystemPromptDetailView(projectPath: projectPath)
        case .security:
            ProjectSecurityView(root: root)
        case .databases:
            DatabasesView(root: root)
        case .features:
            ProjectDocsGate(project: root, page: .features, onShow: show) { FeaturesPage(project: root, docs: $0) }
                .environment(\.featuresServices, FeaturesServices(
                    delivery: ProjectDocsWiring.commentDelivery,
                    agentName: { [weak terminals] id in terminals?.findSession(id)?.displayTitle },
                    activeAgent: { [weak state, weak terminals] in
                        guard let id = state?.selectedSessionID, let session = terminals?.findSession(id),
                              session.isClaudeTerminal, !session.isLibraryAgent else { return nil }
                        return id
                    }))
        case .knowledge:
            ProjectDocsGate(project: root, page: .knowledge, onShow: show) { KnowledgePage(project: root, docs: $0) }
                .environment(\.openDocsFile, DocsFileOpener(open: openFile))
                .environment(\.knowledgeUsage, ProjectDocsWiring.usage)
                .environment(\.homeworkReads, ProjectDocsWiring.reads)
        case .issues:
            ProjectDocsGate(project: root, page: .issues, onShow: show) { IssuesPage(project: root, docs: $0) }
                .environment(\.openDocsFile, DocsFileOpener(open: openFile))
        case .projectTree:
            ProjectDocsGate(project: root, page: .tree, onShow: show) { ProjectTreePage(project: root, docs: $0) }
                .environment(\.openDocsFile, DocsFileOpener(open: openFile))
        }
    }

    /// A docs file opens in the file viewer beside the page when the picked checkout holds it
    /// (the docs folder is in the main checkout); from a worktree it is revealed in Finder.
    private func openFile(_ file: URL) {
        let tree = state.workspace(for: root).fileTree(for: WorktreeChoices.filesRoot(for: root, scope: state.worktreeScope))
        if file.path.hasPrefix(tree.rootPath + "/") {
            tree.reveal(file.path)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }

    /// A docs link led to another docs page: show its Library item.
    private func show(_ page: ProjectDocsPage) {
        state.selectLibraryItem(ProjectDocsLinks.libraryItem(page, projectPath: root.cwd))
    }
}
