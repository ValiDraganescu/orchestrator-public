import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPullRequests

/// The Pull Requests tab (sidebar-less, full-width): one
/// project at a time through the header picker; under it the list +
/// detail (board 1), a review's workspace (board 2) or its compose screen
/// (board 3), per `PullRequestsUIState.route(for:)`.
///
/// Everything behind the UI is `PullRequestStore`. Every call to it runs
/// from an event path and routes a throw into the banner, so a stub that
/// throws `.notImplemented` shows a line, not a crash. All sheets are
/// hoisted here (CLAUDE.md "Sheet hoisting"). The ZStack keeps this view
/// mounted on every tab: refreshes are gated on `state.currentTab`.
struct PullRequestsScreen: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var pullRequests: PullRequestStore
    @StateObject private var ui = PullRequestsUIState()

    private var isVisible: Bool { state.currentTab == .pullRequests }

    private var currentRoot: RootProject? {
        if let id = ui.selectedProjectID, let r = store.findRoot(id) { return r }
        if let id = state.selectedRootID, let r = store.findRoot(id) { return r }
        return store.roots.first
    }

    var body: some View {
        let root = currentRoot
        let remote = root.flatMap { pullRequests.remote(for: $0) }
        // The user's gh login on this project's host; nil until the first
        // refresh completes ("· you", Mine, "as <login>" fall back meanwhile).
        let login = root.flatMap { pullRequests.gitHubLogin(project: $0) }
        VStack(spacing: 0) {
            PullRequestsHeader(
                root: root, roots: store.orderedRoots, remote: remote,
                openCount: root.map { pullRequests.pullRequests[$0.id]?.count ?? 0 } ?? 0,
                isRefreshing: root.map { pullRequests.refreshing.contains($0.id) } ?? false,
                lastRefreshed: root.flatMap { pullRequests.lastRefreshed[$0.id] },
                refreshError: root.flatMap { pullRequests.refreshErrors[$0.id] },
                onSelectProject: { ui.selectedProjectID = $0 },
                onRefresh: { if let root { refresh(root, force: true) } })
            if let message = ui.errorMessage {
                PullRequestErrorBanner(message: message) { ui.errorMessage = nil }
            }
            content(root: root, remote: remote, login: login)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { activate(isVisible) }
        .onChange(of: state.currentTab) { _, tab in activate(tab == .pullRequests) }
        .onChange(of: currentRoot?.id) { _, _ in activate(isVisible) }
        .sheet(item: $ui.findingEditor) { target in
            FindingEditorSheet(target: target, changedPaths: ui.workspaceModel(for: target.reviewID).files.map(\.path)) {
                ui.findingEditor = nil
            }
        }
        .sheet(item: $ui.openFilePrompt) { review in
            OpenFileSheet(changedPaths: ui.workspaceModel(for: review.id).files.map(\.path), open: { path in
                let model = ui.workspaceModel(for: review.id)
                ui.select(path: path, in: review.id)
                if model.diffs[path] == nil, !model.files.contains(where: { $0.path == path }) {
                    Task { await model.loadWholeFile(store: pullRequests, review: review, path: path) }
                }
            }, onDone: { ui.openFilePrompt = nil })
        }
        .sheet(item: $ui.postConfirm) { target in
            // Re-read: the target is a copy taken at click time; an edit
            // committed by that same click is only in the store.
            let review = pullRequests.review(id: target.id) ?? target
            let findings = pullRequests.findings(for: review)
            let paths = Set(ui.workspaceModel(for: review.id).files.map(\.path))
            PostReviewConfirmSheet(
                review: review,
                plan: ReviewMarkdown.willPost(review: review, findings: findings, changedPaths: paths, ownPullRequest: pullRequests.isOwnPullRequest(review)),
                isPosting: ui.busyReviewIDs.contains(review.id),
                onPost: { post(review) },
                onCancel: { ui.postConfirm = nil })
        }
        .sheet(item: $ui.discardConfirm) { review in
            DiscardReviewConfirmSheet(
                review: review, findingCount: pullRequests.findings(for: review).count,
                isDiscarding: ui.busyReviewIDs.contains(review.id),
                onDiscard: { discard(review) },
                onCancel: { ui.discardConfirm = nil })
        }
        .sheet(item: $ui.markdownPreview) { target in
            MarkdownPreviewSheet(target: target) { ui.markdownPreview = nil }
        }
    }

    // MARK: Content

    @ViewBuilder
    private func content(root: RootProject?, remote: GitHubRemote?, login: String?) -> some View {
        if store.roots.isEmpty {
            EmptyState(icon: "arrow.triangle.pull", iconSize: 48, iconColor: Color.secondary.opacity(0.5),
                       title: "No projects open",
                       message: "Open a project in the Projects tab. Pull requests are read from its GitHub remote.")
        } else if let root {
            switch ui.route(for: root.id) {
            case .list:
                listAndDetail(root: root, remote: remote, login: login)
            case .workspace(let reviewID):
                if let review = pullRequests.review(id: reviewID) {
                    ReviewWorkspace(ui: ui, model: ui.workspaceModel(for: review.id), root: root, review: review,
                                    pr: summary(root, review.number),
                                    findings: pullRequests.findings(for: review), isVisible: isVisible)
                        .id(review.id)
                } else {
                    missingReview(root)
                }
            case .compose(let reviewID):
                if let review = pullRequests.review(id: reviewID) {
                    ComposeReview(ui: ui, model: ui.workspaceModel(for: review.id), root: root, review: review,
                                  pr: summary(root, review.number),
                                  findings: pullRequests.findings(for: review), login: login)
                        .id(review.id)
                } else {
                    missingReview(root)
                }
            }
        } else {
            EmptyState(icon: "arrow.triangle.pull", iconSize: 48, iconColor: Color.secondary.opacity(0.5), title: "Select a project")
        }
    }

    @ViewBuilder
    private func listAndDetail(root: RootProject, remote: GitHubRemote?, login: String?) -> some View {
        let open = pullRequests.pullRequests[root.id] ?? []
        let merged = pullRequests.mergedPullRequests[root.id] ?? []
        let refreshing = pullRequests.refreshing.contains(root.id)
        let error = pullRequests.refreshErrors[root.id]
        if remote == nil {
            EmptyState(icon: "link.badge.plus", iconSize: 44, iconColor: Color.secondary.opacity(0.5),
                       title: "No GitHub remote on this project.",
                       message: "Pull requests are read from `origin` on github.com through your gh login. Add a GitHub remote to \(root.displayTitle) and refresh.") {
                Button("Refresh") { refresh(root, force: true) }.controlSize(.small)
            }
        } else if let error, open.isEmpty, merged.isEmpty, !refreshing {
            EmptyState(icon: "exclamationmark.triangle", iconSize: 40, iconColor: GitColors.modified,
                       title: "Couldn't read the pull requests", message: error) {
                Button("Try again") { refresh(root, force: true) }.controlSize(.small)
            }
        } else {
            HStack(spacing: 0) {
                PullRequestList(
                    open: open, merged: merged,
                    reviewLookup: { number in
                        let review = liveReview(root, number)
                        return (review, review.map { pullRequests.findings(for: $0).count } ?? 0)
                    },
                    filter: $ui.filter, search: $ui.search,
                    selectedNumber: ui.selectedNumber(for: root.id),
                    login: login, isRefreshing: refreshing,
                    select: { ui.select(number: $0, in: root.id) })
                .frame(maxWidth: .infinity)
                if let number = ui.selectedNumber(for: root.id), let pr = (open + merged).first(where: { $0.number == number }) {
                    Divider()
                    let review = liveReview(root, number)
                    PullRequestDetailPane(
                        root: root, pr: pr, review: review,
                        findingCount: review.map { pullRequests.findings(for: $0).count } ?? 0,
                        isStarting: ui.startingNumbers.contains(number),
                        onStart: { detail, engine, agent, model, effort in
                            startReview(root: root, detail: detail, engine: engine, agent: agent, model: model, effort: effort)
                        },
                        onOpen: { review in
                            ui.setRoute(review.status == .posted ? .compose(reviewID: review.id) : .workspace(reviewID: review.id), in: root.id)
                        })
                    .frame(width: 420)
                }
            }
            // List and detail are content: one rounded sheet under the
            // glass header.
            .contentSheet()
            .padding([.horizontal, .bottom], AppShellTokens.paddingM)
            // The list and the detail scroll under the floating dock.
            .scrollsUnderFloatingBars()
        }
    }

    private func missingReview(_ root: RootProject) -> some View {
        EmptyState(icon: "questionmark.folder", iconSize: 40, title: "That review is gone", message: "It was discarded or never saved.") {
            Button("Back to the list") { ui.setRoute(.list, in: root.id) }.controlSize(.small)
        }
    }

    /// A discarded review is history, not a state the list or the detail
    /// show: the PR reads "none" and offers a fresh Start review.
    private func liveReview(_ root: RootProject, _ number: Int) -> ReviewRecord? {
        guard let review = pullRequests.review(project: root, number: number), review.status != .discarded else { return nil }
        return review
    }

    private func summary(_ root: RootProject, _ number: Int) -> PullRequestSummary? {
        ((pullRequests.pullRequests[root.id] ?? []) + (pullRequests.mergedPullRequests[root.id] ?? [])).first { $0.number == number }
    }

    // MARK: Store calls (event paths only)

    private func activate(_ visible: Bool) {
        guard visible, let root = currentRoot else { return }
        refresh(root, force: false)
    }

    /// First visit fetches; later visits keep what's there until Refresh.
    private func refresh(_ root: RootProject, force: Bool) {
        guard pullRequests.remote(for: root) != nil else { return }
        guard force || (pullRequests.lastRefreshed[root.id] == nil && pullRequests.refreshErrors[root.id] == nil) else { return }
        guard !pullRequests.refreshing.contains(root.id) else { return }
        Task { await pullRequests.refresh(project: root) }
    }

    private func startReview(root: RootProject, detail: PullRequestDetail, engine: AgentEngine, agent: String?, model: String?, effort: String?) {
        let number = detail.summary.number
        Task {
            ui.startingNumbers.insert(number)
            defer { ui.startingNumbers.remove(number) }
            await ui.perform("Start review") {
                let review = try await pullRequests.startReview(project: root, detail: detail, engine: engine, agent: agent, model: model, effort: effort)
                ui.setRoute(.workspace(reviewID: review.id), in: root.id)
            }
        }
    }

    private func post(_ review: ReviewRecord) {
        Task {
            ui.busyReviewIDs.insert(review.id)
            defer { ui.busyReviewIDs.remove(review.id) }
            await ui.perform("Post review") {
                _ = try await pullRequests.postReview(review: review)
                ui.postConfirm = nil
            }
            if ui.errorMessage != nil { ui.postConfirm = nil }
        }
    }

    private func discard(_ review: ReviewRecord) {
        Task {
            ui.busyReviewIDs.insert(review.id)
            defer { ui.busyReviewIDs.remove(review.id) }
            await ui.perform("Discard review") {
                try await pullRequests.discardReview(review: review)
                ui.setRoute(.list, in: review.projectID)
            }
            ui.discardConfirm = nil
        }
    }
}

#Preview("Screen (no projects)") {
    PullRequestsScreen()
        .environmentObject(AppState())
        .environmentObject(TerminalStore())
        .environmentObject(PullRequestsMockData.emptyStore())
        .frame(width: 1200, height: 700)
}
