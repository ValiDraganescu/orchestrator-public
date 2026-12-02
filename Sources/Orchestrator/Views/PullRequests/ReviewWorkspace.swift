import SwiftUI
import OrchestratorCore
import OrchestratorShared
import OrchestratorUI
import OrchestratorPullRequests
import OrchestratorSyntax

/// Board 2: findings column | diff pane | the reviewer's terminal, under
/// a header with ‹ PRs, the PR facts, the review's status, "Re-run first
/// pass" and "Compose review · k of n →". Seam widths persist in
/// `@AppStorage`. Every store call runs from a click, never from `body`.
struct ReviewWorkspace: View {
    @EnvironmentObject private var store: PullRequestStore
    @EnvironmentObject private var terminals: TerminalStore
    @EnvironmentObject private var state: AppState
    @ObservedObject var ui: PullRequestsUIState
    /// The review's diff cache (`ui.workspaceModel(for:)`), observed here
    /// so the changed paths and the default file follow its loads.
    @ObservedObject var model: ReviewWorkspaceModel
    let root: RootProject
    let review: ReviewRecord
    /// The PR as the list knows it (nil when the list hasn't loaded).
    let pr: PullRequestSummary?
    let findings: [Finding]
    let isVisible: Bool

    @AppStorage("pullRequests.findingsWidth") private var findingsWidth: Double = 300
    @AppStorage("pullRequests.reviewerWidth") private var reviewerWidth: Double = 440
    @AppStorage("pullRequests.filesWidth") private var filesWidth: Double = 260
    /// The panes' row width, which the kept widths are fitted to (`panes`).
    @State private var rowWidth: CGFloat = 0

    static let findingsRange: ClosedRange<CGFloat> = 240...520
    static let filesRange: ClosedRange<CGFloat> = 180...520
    static let reviewerRange: ClosedRange<CGFloat> = 320...900
    /// The least the diff is left before the other panes give way, plus
    /// the three 9pt seams.
    private static let diffRoom: CGFloat = 240 + 27

    /// Findings, files and reviewer widths as dragged, squeezed (down to
    /// their minimums) when the window is too narrow for them and a
    /// readable diff, so the workspace never grows past the window. The
    /// dragged widths are kept and come back when it widens.
    private var panes: (findings: CGFloat, files: CGFloat, reviewer: CGFloat) {
        let fit = PaneFit.squeeze(
            [CGFloat(findingsWidth), CGFloat(filesWidth), CGFloat(reviewerWidth)],
            minimums: [Self.findingsRange.lowerBound, Self.filesRange.lowerBound, Self.reviewerRange.lowerBound],
            into: rowWidth > 0 ? max(1, rowWidth - Self.diffRoom) : 0)
        return (fit[0], fit[1], fit[2])
    }
    @State private var selection: DiffSelection?

    private var changedPaths: Set<String> { Set(model.files.map(\.path)) }
    private var includedCount: Int { findings.filter(\.included).count }

    var body: some View {
        let panes = panes
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                FindingsColumn(
                    findings: findings,
                    changedPaths: changedPaths,
                    selectedID: ui.selectedFindingID(for: review.id),
                    select: open(finding:),
                    setIncluded: setIncluded,
                    edit: { ui.findingEditor = FindingEditorTarget(reviewID: review.id, existing: $0) },
                    delete: delete(finding:),
                    newFinding: { ui.findingEditor = FindingEditorTarget(reviewID: review.id, path: ui.selectedPath(for: review.id)) })
                .frame(width: panes.findings)
                PaneSplitter(width: Binding(get: { panes.findings }, set: { findingsWidth = Double($0) }), range: Self.findingsRange, edge: .leading)
                DiffPane(
                    model: model, review: review, findings: findings,
                    selectedPath: ui.selectedPath(for: review.id),
                    selectedFindingID: ui.selectedFindingID(for: review.id),
                    isVisible: isVisible,
                    selection: $selection,
                    selectPath: { ui.select(path: $0, in: review.id); selection = nil },
                    openAnyFile: { ui.openFilePrompt = review },
                    onSelectFinding: open(finding:),
                    onAsk: ask,
                    onNewFinding: newFinding,
                    onEditInCompose: { finding in
                        ui.select(findingID: finding.id, in: review.id)
                        ui.setRoute(.compose(reviewID: review.id), in: root.id)
                    },
                    filesWidth: Binding(get: { panes.files }, set: { filesWidth = Double($0) }))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                PaneSplitter(width: Binding(get: { panes.reviewer }, set: { reviewerWidth = Double($0) }), range: Self.reviewerRange, edge: .trailing)
                ReviewerPane(
                    review: review, isVisible: isVisible,
                    onResume: resumeReviewer,
                    onStartAgain: startAgain,
                    onShowInProjects: showInProjects)
                .frame(width: panes.reviewer)
            }
            // The width it's given, never what the panes ask for.
            .frame(minWidth: 0, maxWidth: .infinity)
            .clipped()
            .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { rowWidth = $0 }
            // The three panes are content: one rounded sheet under the
            // glass header.
            .contentSheet()
            .padding([.horizontal, .bottom], AppShellTokens.paddingM)
        }
        .onAppear(perform: pickDefaultPath)
        .onChange(of: model.files.map(\.path)) { _, _ in pickDefaultPath() }
    }

    // MARK: Header

    private var header: some View {
        GlassBarRow(spacing: AppShellTokens.paddingL) {
            Button {
                ui.setRoute(.list, in: root.id)
            } label: {
                Label("PRs", systemImage: "chevron.left")
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .help("Back to the list; the review keeps running")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: AppShellTokens.paddingM) {
                    MonoText("\(root.displayTitle) · #\(review.number)")
                    if let pr { CheckRollupChip(rollup: pr.checks, size: .compact) }
                    MonoText("head \(PullRequestFormatting.shortSHA(review.headSHA))")
                    if let worktree = review.worktreePath {
                        MonoText("worktree \((worktree as NSString).abbreviatingWithTildeInPath)")
                            .truncationMode(.middle)
                    }
                }
                HStack(spacing: 6) {
                    Text(pr?.title ?? "Pull request #\(review.number)")
                        .scaledFont(.system(size: 13, weight: .bold))
                        .lineLimit(1)
                    if let pr {
                        Text("· \(pr.author)")
                            .scaledFont(.system(size: 13))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                    }
                }
            }
            Spacer()
            ReviewClockPill(review: review, findingCount: findings.count,
                            session: review.sessionID.flatMap { terminals.findSession($0) })
            if let verdict = review.suggestedVerdict {
                Chip(label: "suggests \(PullRequestFormatting.postedVerdict(verdict))", color: PullRequestFormatting.verdictColor(verdict), size: .compact)
            }
            Button("Re-run first pass") {
                Task { await ui.perform("Re-run first pass") { try await store.rerunFirstPass(review: review) } }
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .disabled(review.sessionID == nil || ui.busyReviewIDs.contains(review.id))
            .help("Deliver the first-pass brief to the reviewer again")
            Button {
                ui.setRoute(.compose(reviewID: review.id), in: root.id)
            } label: {
                Label("Compose review · \(includedCount) of \(findings.count)", systemImage: "arrow.right")
                    .labelStyle(.titleOnly)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
    }

    // MARK: Actions

    /// The first changed file is picked once the paths arrive, unless the
    /// review already had a file open.
    private func pickDefaultPath() {
        guard ui.selectedPath(for: review.id) == nil, let first = model.files.first else { return }
        ui.select(path: first.path, in: review.id)
    }

    private func open(finding: Finding) {
        ui.select(findingID: finding.id, in: review.id)
        if let path = finding.path, path != ui.selectedPath(for: review.id) {
            ui.select(path: path, in: review.id)
            selection = nil
        }
    }

    private func setIncluded(_ finding: Finding, _ included: Bool) {
        do {
            _ = try store.updateFinding(id: finding.id, included: included)
        } catch {
            ui.fail(error, context: included ? "Include finding" : "Keep finding local")
        }
    }

    private func delete(finding: Finding) {
        do {
            try store.deleteFinding(id: finding.id)
            if ui.selectedFindingID(for: review.id) == finding.id { ui.select(findingID: nil, in: review.id) }
        } catch {
            ui.fail(error, context: "Delete finding")
        }
    }

    /// The quoted lines land at the reviewer's prompt and the terminal
    /// takes the keyboard, so the operator can finish the sentence at once.
    private func ask(path: String, selection: DiffSelection, layout: DiffLayout) {
        do {
            try store.typeIntoReviewer(review: review, text: selection.prompt(path: path, in: layout))
            self.selection = nil
            if let id = review.sessionID, let view = terminals.findSession(id)?.view, let window = view.window {
                window.makeFirstResponder(view)
            }
        } catch {
            ui.fail(error, context: "Ask the reviewer")
        }
    }

    private func newFinding(path: String, selection: DiffSelection, layout: DiffLayout) {
        let range = selection.headRange(in: layout)
        ui.findingEditor = FindingEditorTarget(
            reviewID: review.id, path: path, line: range?.lowerBound,
            quotedLines: selection.lines(in: layout).map { "> " + $0.text }.joined(separator: "\n"))
        self.selection = nil
    }

    /// Detached reviewer: a new review on the same head boots a fresh
    /// terminal in a worktree; the store decides whether it reuses this
    /// record's findings.
    private func startAgain() {
        Task {
            ui.busyReviewIDs.insert(review.id)
            defer { ui.busyReviewIDs.remove(review.id) }
            await ui.perform("Start the reviewer again") {
                let detail = try await store.detail(project: root, number: review.number)
                let fresh = try await store.startReview(project: root, detail: detail, engine: review.engine, agent: review.agent, model: review.model, effort: review.effort)
                ui.setRoute(.workspace(reviewID: fresh.id), in: root.id)
            }
        }
    }

    /// A reviewer that rehydrated paused after an app relaunch comes back
    /// in place; the pane mounts its terminal once `session.view` is set.
    private func resumeReviewer() {
        do {
            try store.resumeReviewer(review: review)
        } catch {
            ui.fail(error, context: "Resume the reviewer")
        }
    }

    private func showInProjects(_ session: TerminalSession) {
        state.selectRoot(root.id, store: terminals)
        state.selectTerminalSession(session.id)
        state.currentTab = .projects
    }
}
