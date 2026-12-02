import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPullRequests

/// Board 1's right pane for the selected PR: facts, checks, the body's
/// template sections and the "Review session" box. The detail (body,
/// checks, files) is fetched through the store when the selection
/// changes; the summary row is shown meanwhile.
struct PullRequestDetailPane: View {
    @EnvironmentObject private var store: PullRequestStore
    let root: RootProject?
    let pr: PullRequestSummary
    let review: ReviewRecord?
    let findingCount: Int
    let isStarting: Bool
    let onStart: (_ detail: PullRequestDetail, _ engine: AgentEngine, _ agent: String?, _ model: String?, _ effort: String?) -> Void
    let onOpen: (ReviewRecord) -> Void

    @State private var detail: PullRequestDetail?
    @State private var detailError: String?
    @State private var loading = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingXL) {
                facts
                checks
                ReviewSessionBox(
                    root: root, pr: pr, review: review, findingCount: findingCount, isStarting: isStarting,
                    onStart: { engine, agent, model, effort in
                        // Without the detail (body / checks / files) the
                        // brief would be empty: start from a minimal one so
                        // the stub error path still shows the flow.
                        let d = detail ?? PullRequestDetail(summary: pr, body: "", commitCount: 0, checks: [], files: [])
                        onStart(d, engine, agent, model, effort)
                    },
                    onOpen: onOpen)
                .disabled(root == nil)
                if let detail {
                    PullRequestBodySections(markdownBody: detail.body)
                } else if loading {
                    VStack(alignment: .leading, spacing: 6) {
                        SkeletonLine(width: .long)
                        SkeletonLine(width: .full)
                        SkeletonLine(width: .medium)
                    }
                }
                if let detailError {
                    Label(detailError, systemImage: "exclamationmark.triangle")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(GitColors.modified)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .padding(AppShellTokens.paddingXL)
        }
        .background(AppShellTokens.panelBackground, in: Rectangle())
        .task(id: "\(root?.id.uuidString ?? "")#\(pr.number)@\(pr.headSHA)") { await load() }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 6) {
            MonoText("#\(pr.number) · head \(PullRequestFormatting.shortSHA(pr.headSHA))")
            Text(pr.title)
                .scaledFont(.system(size: 15, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: 4) {
                Text("\(pr.author) opened \(PullRequestFormatting.age(pr.createdAt)) ago ·")
                MonoText("\(pr.headRef) → \(pr.baseRef)")
                if let detail {
                    Text("· \(detail.commitCount) commit\(detail.commitCount == 1 ? "" : "s")")
                }
            }
            .scaledFont(.system(size: 11))
            .foregroundStyle(AppShellTokens.secondaryInk)
            HStack(spacing: AppShellTokens.paddingM) {
                Button {
                    if let url = URL(string: pr.url) { NSWorkspace.shared.open(url) }
                } label: {
                    Label("Open on GitHub", systemImage: "arrow.up.right.square")
                        .scaledFont(.system(size: 11))
                }
                .buttonStyle(.link)
                if pr.isDraft { Chip(label: "draft", color: .secondary, size: .compact) }
                if pr.state == .merged { Chip(label: "merged", color: .purple, size: .compact) }
            }
        }
    }

    @ViewBuilder
    private var checks: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SectionLabel("Checks")
                Spacer()
                CheckRollupChip(rollup: pr.checks, size: .compact)
            }
            if let detail, !detail.checks.isEmpty {
                ForEach(detail.checks) { check in
                    HStack(spacing: AppShellTokens.paddingM) {
                        CheckStatusGlyph(status: check.status)
                            .scaledFont(.system(size: 12))
                        if let url = check.url, let link = URL(string: url) {
                            Link(check.name, destination: link)
                                .scaledFont(.system(size: 12))
                        } else {
                            Text(check.name).scaledFont(.system(size: 12))
                        }
                        Spacer()
                        MonoText(PullRequestFormatting.duration(check.durationSeconds), size: 10)
                    }
                    .padding(.vertical, 4)
                    .overlay(alignment: .bottom) { Divider().opacity(0.5) }
                }
            } else if !loading {
                Text(detail == nil ? "Checks load with the detail." : "No checks on this head.")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
        }
    }

    private func load() async {
        guard let root else { detail = nil; return }
        loading = true
        defer { loading = false }
        do {
            detail = try await store.detail(project: root, number: pr.number)
            detailError = nil
        } catch {
            detail = nil
            detailError = ReviewWorkspaceModel.describe(error)
        }
    }
}

#Preview("Detail (stub store)") {
    PullRequestDetailPane(root: nil, pr: PullRequestsMockData.open[0], review: nil, findingCount: 0, isStarting: false,
                          onStart: { _, _, _, _, _ in }, onOpen: { _ in })
        .environmentObject(PullRequestsMockData.emptyStore())
        .frame(width: 420, height: 700)
}
