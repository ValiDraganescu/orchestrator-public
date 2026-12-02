import AppKit
import OrchestratorCore
import OrchestratorProjectDocs
import SwiftUI

/// Follows a link a docs page handed to `onOpen`: pass `openDocsLink` straight to
/// `DocsWebView` / `DocsMarkdownView`. Set by `ProjectDocsGate`.
struct DocsLinkOpener {
    let open: (DocsLink) -> Void

    func callAsFunction(_ link: DocsLink) { open(link) }
}

extension EnvironmentValues {
    /// Opens a docs link in the page that shows it. Does nothing outside `ProjectDocsGate`.
    @Entry var openDocsLink = DocsLinkOpener { _ in }
}

@MainActor
enum ProjectDocsLinks {
    /// Points the project's docs navigation at the link and returns the Library page that shows
    /// it. A link that leaves the docs (a source file, a served folder) is revealed in Finder
    /// when the page server would serve it, and nil comes back.
    @discardableResult
    static func route(_ link: DocsLink, store: ProjectDocsStore) -> ProjectDocsPage? {
        let navigation = store.navigation(for: link.projectID)
        if let page = navigation.open(link, folder: store.folder(of: link.projectID)) { return page }
        if let url = link.url {
            let roots = store.pageRoots
            Task.detached {
                guard let file = roots.file(for: url) else { return }
                await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }
        }
        return nil
    }

    /// The Library item of a page.
    static func libraryItem(_ page: ProjectDocsPage, projectPath: String) -> LibrarySelection {
        switch page {
        case .features: return .features(projectPath: projectPath)
        case .knowledge: return .knowledge(projectPath: projectPath)
        case .issues: return .issues(projectPath: projectPath)
        case .tree: return .projectTree(projectPath: projectPath)
        }
    }
}
