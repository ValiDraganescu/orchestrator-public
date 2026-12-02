import Foundation
import SwiftUI
import OrchestratorCore
import OrchestratorPullRequests

/// Where the Pull Requests tab is inside one project: the list, a review's
/// workspace or its compose screen. Kept per project (CLAUDE.md
/// "Navigation state belongs to the place").
enum PullRequestsRoute: Hashable {
    case list
    case workspace(reviewID: String)
    case compose(reviewID: String)
}

enum PullRequestFilter: String, CaseIterable, Hashable {
    case open
    case needsReview
    case mine
    case merged

    var label: String {
        switch self {
        case .open: return "Open"
        case .needsReview: return "Needs my review"
        case .mine: return "Mine"
        case .merged: return "Merged"
        }
    }
}

/// What `FindingEditorSheet` edits: a new finding (optionally pre-anchored
/// from a diff selection) or an existing one.
struct FindingEditorTarget: Identifiable, Hashable {
    let id = UUID()
    let reviewID: String
    var existing: Finding?
    var path: String?
    var line: Int?
    /// Selected diff lines, quoted into the body as evidence.
    var quotedLines: String?
}

struct MarkdownPreviewTarget: Identifiable, Hashable {
    let id = UUID()
    let title: String
    let markdown: String
}

/// In-memory UI state of the Pull Requests tab, owned by
/// `PullRequestsScreen`. Everything that is per project is keyed by the
/// project id so switching projects and back lands where you were. Every
/// sheet the tab shows is driven from here (CLAUDE.md "Sheet hoisting").
@MainActor
final class PullRequestsUIState: ObservableObject {
    /// The project the header picker chose; nil = follow the Projects tab.
    @Published var selectedProjectID: UUID?
    @Published private(set) var selectedNumbers: [UUID: Int] = [:]
    @Published private(set) var routes: [UUID: PullRequestsRoute] = [:]
    @Published var filter: PullRequestFilter = .open
    @Published var search = ""
    /// Selected file per review id.
    @Published private(set) var selectedPaths: [String: String] = [:]
    /// Selected finding per review id.
    @Published private(set) var selectedFindingIDs: [String: String] = [:]

    // Sheets, hoisted on the screen.
    @Published var findingEditor: FindingEditorTarget?
    @Published var postConfirm: ReviewRecord?
    @Published var discardConfirm: ReviewRecord?
    @Published var markdownPreview: MarkdownPreviewTarget?
    /// Review id whose "Open any file…" prompt is up.
    @Published var openFilePrompt: ReviewRecord?

    /// The last store failure, shown as an inline banner until dismissed.
    @Published var errorMessage: String?
    /// Reviews with a start / post / discard in flight.
    @Published var busyReviewIDs: Set<String> = []
    /// PR numbers with `startReview` in flight.
    @Published var startingNumbers: Set<Int> = []

    /// Diff / changed-paths cache per review id. Not published: the models
    /// publish their own changes.
    private var workspaceModels: [String: ReviewWorkspaceModel] = [:]

    // MARK: Per-project accessors

    func selectedNumber(for projectID: UUID) -> Int? { selectedNumbers[projectID] }

    func select(number: Int?, in projectID: UUID) {
        selectedNumbers[projectID] = number
    }

    func route(for projectID: UUID) -> PullRequestsRoute { routes[projectID] ?? .list }

    func setRoute(_ route: PullRequestsRoute, in projectID: UUID) {
        routes[projectID] = route
    }

    func selectedPath(for reviewID: String) -> String? { selectedPaths[reviewID] }

    func select(path: String?, in reviewID: String) {
        selectedPaths[reviewID] = path
    }

    func selectedFindingID(for reviewID: String) -> String? { selectedFindingIDs[reviewID] }

    func select(findingID: String?, in reviewID: String) {
        selectedFindingIDs[reviewID] = findingID
    }

    /// Lazily created; creating one publishes nothing, so reading it from
    /// `body` is render-safe.
    func workspaceModel(for reviewID: String) -> ReviewWorkspaceModel {
        if let model = workspaceModels[reviewID] { return model }
        let model = ReviewWorkspaceModel(reviewID: reviewID)
        workspaceModels[reviewID] = model
        return model
    }

    // MARK: Errors

    func fail(_ error: Error, context: String) {
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        errorMessage = "\(context): \(text)"
        Log.info("PullRequests: \(context) failed: \(text)")
    }

    /// Run a store call from an event path, routing a throw to the banner.
    func perform(_ context: String, _ work: @MainActor () async throws -> Void) async {
        do {
            try await work()
        } catch {
            fail(error, context: context)
        }
    }
}
