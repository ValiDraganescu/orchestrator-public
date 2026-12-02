import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPullRequests

/// Board 3: verdict segmented control, the summary comment (written from
/// the included findings at post time unless the operator writes one), one
/// `InlineCommentCard` per finding, and the "Will post" aside with Post /
/// Copy as Markdown / Discard / Preview. The confirmations are sheets
/// hoisted on the screen (`postConfirm`, `discardConfirm`).
struct ComposeReview: View {
    @EnvironmentObject private var store: PullRequestStore
    @ObservedObject var ui: PullRequestsUIState
    /// The review's diff cache (`ui.workspaceModel(for:)`), observed so the
    /// anchored lines appear as the diffs load.
    @ObservedObject var model: ReviewWorkspaceModel
    let root: RootProject
    let review: ReviewRecord
    let pr: PullRequestSummary?
    let findings: [Finding]
    /// The user's gh login (`store.gitHubLogin(project:)`), for "as <login>";
    /// nil until the project's first refresh completes.
    let login: String?

    /// Local buffer for the operator's own summary (the posted one once
    /// posted), saved as typed.
    @State private var summaryDraft = ""
    /// The reviewer's proof-test commits, pushed to the PR with the review.
    @State private var testCommits: [ReviewerCommit] = []
    @FocusState private var summaryFocused: Bool

    private var changedPaths: Set<String> { Set(model.files.map(\.path)) }
    private var plan: ReviewMarkdown.WillPost { ReviewMarkdown.willPost(review: review, findings: findings, changedPaths: changedPaths, ownPullRequest: ownPullRequest) }
    /// GitHub takes only a comment from the PR's own author.
    private var ownPullRequest: Bool { store.isOwnPullRequest(review) }
    private var included: [Finding] { findings.filter(\.included) }
    private var posted: Bool { review.status == .posted }

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: AppShellTokens.paddingXL) {
                        verdictSection
                        summarySection
                        commentsSection
                        Spacer(minLength: 40)
                    }
                    .padding(AppShellTokens.paddingXL)
                    .frame(maxWidth: 820, alignment: .leading)
                }
                .frame(maxWidth: .infinity)
                Divider()
                aside
                    .frame(width: 360)
            }
            // The draft and its aside are content: one rounded sheet under
            // the glass header.
            .contentSheet()
            .padding([.horizontal, .bottom], AppShellTokens.paddingM)
        }
        .disabled(ui.busyReviewIDs.contains(review.id))
        .onAppear { summaryDraft = shownSummary }
        .onChange(of: shownSummary) { _, new in if !summaryFocused { summaryDraft = new } }
        .task(id: review.id) {
            testCommits = await store.reviewerCommits(review: review)
            // The anchored lines come from the diffs: load every included
            // finding's file once the changed paths are known.
            await model.loadFiles(store: store, review: review)
            for path in Set(included.compactMap(\.path)) where model.diffs[path] == nil {
                await model.loadDiff(store: store, review: review, path: path)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        GlassBarRow(spacing: AppShellTokens.paddingL) {
            Button {
                ui.setRoute(.workspace(reviewID: review.id), in: root.id)
            } label: {
                Label("Workspace", systemImage: "chevron.left")
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: AppShellTokens.paddingM) {
                    MonoText("\(root.displayTitle) · #\(review.number)")
                    MonoText("head \(PullRequestFormatting.shortSHA(review.headSHA))")
                    if posted {
                        Chip(label: "posted \(PullRequestFormatting.age(review.postedAt ?? review.updatedAt)) ago", color: GitColors.added, size: .compact)
                    } else {
                        Chip(label: "draft · saved \(PullRequestFormatting.age(review.updatedAt)) ago", color: .secondary, size: .compact)
                    }
                }
                HStack(spacing: 6) {
                    Text(posted ? "Posted review" : "Compose the review")
                        .scaledFont(.system(size: 13, weight: .bold))
                    Text("· \(included.count) of \(findings.count) findings selected")
                        .scaledFont(.system(size: 13))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
            Spacer()
            if let pr {
                Button {
                    if let url = URL(string: pr.url) { NSWorkspace.shared.open(url) }
                } label: {
                    Label("Open on GitHub", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
    }

    // MARK: Sections

    private var verdictSection: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            SectionLabel("Verdict")
            if ownPullRequest && !posted {
                Text(ReviewVerdict.comment.label)
                    .scaledFont(.system(size: 12, weight: .medium))
                Text("your own pull request: GitHub doesn't let its author approve or request changes")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            } else {
                verdictPicker
            }
        }
    }

    @ViewBuilder
    private var verdictPicker: some View {
            Picker("Verdict", selection: Binding(
                get: { review.effectiveVerdict },
                set: { store.setVerdict(review: review, verdict: $0) })) {
                ForEach(ReviewVerdict.allCases, id: \.self) { v in Text(v.label).tag(v) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(posted)
            if review.verdict == nil {
                Text(review.suggestedVerdict == nil ? "no suggestion yet" : "reviewer suggested")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            } else if let suggested = review.suggestedVerdict, suggested != review.verdict {
                Button("reviewer suggested \(PullRequestFormatting.postedVerdict(suggested)) · use it") {
                    store.setVerdict(review: review, verdict: nil)
                }
                .buttonStyle(.link)
                .scaledFont(.system(size: 11))
            }
    }

    /// Before posting only the operator's own text: the summary comment
    /// is written from the included findings when the review is posted.
    private var shownSummary: String { posted ? review.postedSummary : (review.editedSummary ?? "") }

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            HStack(spacing: AppShellTokens.paddingM) {
                SectionLabel("Summary comment")
                if posted {
                    Chip(label: review.editedSummary != nil ? "written by you" : "written at post", color: .secondary, size: .compact)
                } else if review.editedSummary != nil {
                    Chip(label: "written by you", color: GitColors.modified, size: .compact)
                } else {
                    Chip(label: "written when you post", color: .secondary, size: .compact)
                }
                Spacer()
                if review.editedSummary != nil && !posted {
                    Button("Write it when I post") {
                        summaryDraft = ""
                        store.setEditedSummary(review: review, text: nil)
                    }
                    .buttonStyle(.link)
                    .scaledFont(.system(size: 11))
                }
            }
            TextEditor(text: $summaryDraft)
                .scaledFont(.system(size: 12.5))
                .scrollContentBackground(.hidden)
                .padding(AppShellTokens.paddingS)
                .frame(minHeight: 150, maxHeight: 320)
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                        .fill(Color.black.opacity(0.25))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                        .stroke(summaryFocused ? Color.accentColor.opacity(0.6) : AppShellTokens.cardStroke, lineWidth: 1)
                )
                .overlay(alignment: .topLeading) {
                    if summaryDraft.isEmpty && !posted {
                        Text("Written from the comments you include when you post: what the author is asked to change, not what the PR does. Type here to write it yourself.")
                            .scaledFont(.system(size: 12.5))
                            .foregroundStyle(AppShellTokens.tertiaryInk)
                            .padding(AppShellTokens.paddingS + 5)
                            .allowsHitTesting(false)
                    }
                }
                .focused($summaryFocused)
                .disabled(posted)
                // Saved as typed: a click on Copy / Preview / Post does not
                // blur a text view on macOS, so blur alone lost the last edit.
                .onChange(of: summaryDraft) { _, _ in if summaryFocused { commitSummary() } }
                .onChange(of: summaryFocused) { _, focused in if !focused { commitSummary() } }
        }
    }

    private var commentsSection: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            SectionLabel("Inline comments · \(included.count) selected")
            if findings.isEmpty {
                Text("No findings. The review posts with the summary only.")
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            ForEach(included) { finding in
                card(finding)
            }
            let local = findings.filter { !$0.included }
            if !local.isEmpty {
                SectionLabel("Kept local · \(local.count)")
                    .padding(.top, AppShellTokens.paddingM)
                ForEach(local) { finding in
                    card(finding)
                }
            }
        }
    }

    private func card(_ finding: Finding) -> some View {
        InlineCommentCard(
            finding: finding,
            anchoredLines: anchoredDiffLines(for: finding, in: finding.path.flatMap { model.layouts[$0] }),
            isGeneral: PullRequestFormatting.isGeneralComment(finding, changedPaths: changedPaths),
            setIncluded: { included in
                do { _ = try store.updateFinding(id: finding.id, included: included) } catch { ui.fail(error, context: "Include finding") }
                if included, let path = finding.path, model.diffs[path] == nil {
                    Task { await model.loadDiff(store: store, review: review, path: path) }
                }
            },
            setEditedBody: { text in
                do { _ = try store.updateFinding(id: finding.id, editedBody: .some(text)) } catch { ui.fail(error, context: "Edit comment") }
            })
        .disabled(posted)
    }

    // MARK: Aside

    private var aside: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            SectionLabel(posted ? "Posted" : "Will post")
            VStack(spacing: 0) {
                kv("as") {
                    HStack(spacing: 4) {
                        Text(login ?? "your gh login").scaledFont(.system(size: 12, weight: .semibold))
                        Text(login == nil ? "(loading)" : "(your gh login)").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                    }
                }
                kv("review") {
                    Chip(label: plan.verdict.label, color: PullRequestFormatting.verdictColor(plan.verdict), size: .compact)
                }
                kv("summary comment") {
                    Text(summaryLabel)
                }
                kv("inline comments") {
                    HStack(spacing: 4) {
                        Text("\(plan.inline.count) on")
                        MonoText(PullRequestFormatting.shortSHA(review.headSHA), size: 11, color: .primary)
                    }
                }
                kv("general comments") {
                    HStack(spacing: 4) {
                        Text("\(plan.general.count)")
                        if !plan.general.isEmpty {
                            Text("(outside the diff)").foregroundStyle(AppShellTokens.secondaryInk)
                        }
                    }
                }
                kv("tests") { testsLabel }
                kv("kept local", last: true) { Text(plan.keptLocalLabel) }
            }
            .padding(.horizontal, AppShellTokens.paddingL)
            .padding(.vertical, AppShellTokens.paddingXS)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
            if let url = review.postedURL, posted {
                Link("View on GitHub ↗", destination: URL(string: url) ?? URL(fileURLWithPath: "/"))
                    .scaledFont(.system(size: 12))
            } else {
                Button {
                    commitSummary()
                    ui.postConfirm = currentReview
                } label: {
                    HStack { Spacer(); Text("Post review to GitHub"); Spacer() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                // Nothing to say: no comments, no summary of the operator's,
                // and a verdict GitHub will not take with an empty body.
                .disabled(review.editedSummary == nil && included.isEmpty && review.effectiveVerdict != .approve)
            }
            HStack(spacing: AppShellTokens.paddingM) {
                Button {
                    commitSummary()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(markdown, forType: .string)
                } label: {
                    HStack { Spacer(); Text("Copy as Markdown"); Spacer() }
                }
                if !posted {
                    Button("Discard draft", role: .destructive) { ui.discardConfirm = review }
                        .foregroundStyle(GitColors.deleted)
                }
            }
            Spacer()
            Button {
                commitSummary()
                ui.markdownPreview = MarkdownPreviewTarget(title: "Review of #\(review.number) as GitHub shows it", markdown: markdown)
            } label: {
                HStack { Spacer(); Text("Preview as GitHub shows it"); Spacer() }
            }
        }
        .padding(AppShellTokens.paddingXL)
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    private func kv<V: View>(_ label: String, last: Bool = false, @ViewBuilder value: () -> V) -> some View {
        HStack {
            Text(label).foregroundStyle(AppShellTokens.secondaryInk)
            Spacer()
            value()
        }
        .scaledFont(.system(size: 12))
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { if !last { Divider().opacity(0.5) } }
    }

    /// The record as the store has it now. `review` is the value the
    /// parent rendered with, so right after `commitSummary()` (same click)
    /// it still carries the old summary; the Markdown must not.
    private var currentReview: ReviewRecord { store.review(id: review.id) ?? review }

    private var markdown: String {
        let fresh = currentReview
        return ReviewMarkdown.render(review: fresh, findings: store.findings(for: fresh), changedPaths: changedPaths, ownPullRequest: store.isOwnPullRequest(fresh))
    }

    /// Before posting: the reviewer's test commits that go with it. After:
    /// what happened to them (this launch).
    @ViewBuilder
    private var testsLabel: some View {
        if posted, let outcome = store.lastTestPush[review.id] {
            switch outcome {
            case .none: Text("none")
            case .pushed(let commits): Text("\(commits.count) pushed to the PR")
            case .notPushed(let reason, let commits):
                Text("\(commits.count) not pushed").foregroundStyle(GitColors.modified).help("Sent as a patch in the review: \(reason)")
            }
        } else if testCommits.isEmpty {
            Text(posted ? "none" : "none committed")
        } else {
            let count = testCommits.count
            Text("\(count) commit\(count == 1 ? "" : "s") · pushed with it")
                .help(testCommits.map { "\($0.sha.prefix(7)) \($0.subject)" }.joined(separator: "\n"))
        }
    }

    private var summaryLabel: String {
        if posted { return review.postedSummary.isEmpty ? "none" : "1" }
        if review.editedSummary != nil { return "1 · yours" }
        return included.isEmpty ? "none" : "1 · written at post"
    }

    private func commitSummary() {
        guard !posted else { return }
        let text = summaryDraft
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if review.editedSummary != nil { store.setEditedSummary(review: review, text: nil) }
        } else if text != review.editedSummary {
            store.setEditedSummary(review: review, text: text)
        }
    }
}

/// "Post review to GitHub" confirmation, hoisted on the screen.
struct PostReviewConfirmSheet: View {
    let review: ReviewRecord
    let plan: ReviewMarkdown.WillPost
    let isPosting: Bool
    let onPost: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            Text("Post this review to GitHub?")
                .scaledFont(.system(size: 15, weight: .semibold))
            Text("One review on pull request #\(review.number) at head \(PullRequestFormatting.shortSHA(review.headSHA)): \(plan.verdict.label.lowercased()), the summary, \(plan.inline.count) inline comment\(plan.inline.count == 1 ? "" : "s") and \(plan.general.count) general comment\(plan.general.count == 1 ? "" : "s"). \(plan.keptLocal.count) finding\(plan.keptLocal.count == 1 ? " stays" : "s stay") local. The reviewer's test commits, if any, are pushed to the PR's branch first. GitHub notifies the author; this cannot be unsent.")
                .scaledFont(.system(size: 12))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction).disabled(isPosting)
                Button(isPosting ? "Posting…" : "Post review", action: onPost).keyboardShortcut(.defaultAction).disabled(isPosting)
            }
        }
        .padding(AppShellTokens.paddingXL)
        .frame(width: 460)
    }
}

/// "Discard draft" confirmation, hoisted on the screen.
struct DiscardReviewConfirmSheet: View {
    let review: ReviewRecord
    let findingCount: Int
    let isDiscarding: Bool
    let onDiscard: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            Text("Discard the review of #\(review.number)?")
                .scaledFont(.system(size: 15, weight: .semibold))
            Text("Closes the reviewer terminal, removes its worktree and drops the draft with its \(findingCount) finding\(findingCount == 1 ? "" : "s"). Nothing was posted.")
                .scaledFont(.system(size: 12))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction).disabled(isDiscarding)
                Button(isDiscarding ? "Discarding…" : "Discard", role: .destructive, action: onDiscard).disabled(isDiscarding)
            }
        }
        .padding(AppShellTokens.paddingXL)
        .frame(width: 440)
    }
}

#Preview("Post confirm") {
    PostReviewConfirmSheet(
        review: PullRequestsMockData.review,
        plan: ReviewMarkdown.willPost(review: PullRequestsMockData.review, findings: PullRequestsMockData.findings, changedPaths: Set(PullRequestsMockData.files.map(\.path))),
        isPosting: false, onPost: {}, onCancel: {})
}
