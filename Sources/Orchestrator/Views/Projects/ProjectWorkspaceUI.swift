import SwiftUI

/// One project's in-memory view state: everything the sidebar and content
/// pane share that isn't worth persisting. Owned by `AppState` (one per
/// project, for the app's lifetime), so switching projects and back keeps
/// the Library shelf, file trees and info-pane tab as they were.
/// What must survive relaunch (selection, worktree scope, the split) lives
/// on `RootProject.navigation` instead.
@MainActor
final class ProjectWorkspaceUI: ObservableObject {
    /// The sidebar's Library shelf.
    @Published var libraryExpanded = true
    @Published var infoMode: InfoMode = .channel
    /// Focused run session in the info pane; nil until one is clicked.
    @Published var focusedRunID: UUID?
    /// Search Everywhere's popup shows (⇧⇧, `AppState.toggleSearchEverywhere`).
    @Published var searchOpen = false
    /// New Scratch File's language popup shows (⌥⌘N, `AppState.toggleNewScratch`).
    @Published var scratchOpen = false
    /// Toast text for a one-shot action, shown over the content pane.
    @Published var lastAction: String?
    /// Project ▸ Library ▸ Security: Findings | Dependencies, the selected
    /// finding and the one whose field report is expanded.
    @Published var securityMode: ProjectSecurityMode = .findings
    @Published var selectedSecurityFindingID: String?
    @Published var expandedSecurityReportID: String?
    /// The findings table's severity filter (empty = all) and order.
    @Published var securitySeverities: Set<SeverityBucket> = []
    @Published var securitySort: SeveritySort = .severityDescending
    /// One file tree per checkout (main or a worktree) — expansion, cached
    /// listings and the open file — so each comes back as it was left.
    /// Plain cache: resolving an entry publishes nothing (body-safe).
    private var fileTrees: [String: FileTreeModel] = [:]

    /// One git-changes model per checkout, same cache rules as `fileTrees`.
    private var gitChanges: [String: GitChangesModel] = [:]

    func gitChanges(for path: String) -> GitChangesModel {
        if let model = gitChanges[path] { return model }
        let model = GitChangesModel(checkout: path)
        gitChanges[path] = model
        return model
    }

    /// One Search Everywhere per checkout, same cache rules as `fileTrees`.
    private var searches: [String: SearchEverywhereModel] = [:]

    func search(for path: String) -> SearchEverywhereModel {
        if let model = searches[path] { return model }
        let model = SearchEverywhereModel(checkout: path)
        searches[path] = model
        return model
    }

    func fileTree(for path: String) -> FileTreeModel {
        if let tree = fileTrees[path] { return tree }
        let tree = FileTreeModel(rootPath: path)
        fileTrees[path] = tree
        return tree
    }
}
