import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPullRequests

/// Board 1's "Review session" box: Engine · Agent · Model · Effort, one
/// caption, "Start review". With a review already on this PR it offers
/// "Open review" instead, and says when the head moved since.
struct ReviewSessionBox: View {
    let root: RootProject?
    let pr: PullRequestSummary
    let review: ReviewRecord?
    let findingCount: Int
    let isStarting: Bool
    let onStart: (_ engine: AgentEngine, _ agent: String?, _ model: String?, _ effort: String?) -> Void
    let onOpen: (ReviewRecord) -> Void

    @State private var engine: AgentEngine = .claude
    @State private var agent = ReviewSessionBox.defaultAgent
    @State private var model = ""
    @State private var effort = ""
    @State private var presets: [String] = []
    @State private var availability: [AgentAvailability] = []

    static let defaultAgent = "orc-pr-reviewer"

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            SectionLabel("Review session")
            if let review, review.status != .discarded {
                existing(review)
            } else {
                pickers
                caption
                Button(action: start) {
                    HStack {
                        Spacer()
                        if isStarting {
                            ProgressView().controlSize(.small)
                            Text("Starting…")
                        } else {
                            Text("Start review")
                        }
                        Spacer()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(isStarting || !canStart)
                .help(startHelp)
            }
        }
        .padding(AppShellTokens.paddingL)
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .stroke(AppShellTokens.cardStroke, lineWidth: 1)
        )
        .onAppear(perform: load)
        .onChange(of: root?.id) { _, _ in load() }
    }

    // MARK: Existing review

    @ViewBuilder
    private func existing(_ review: ReviewRecord) -> some View {
        HStack(spacing: AppShellTokens.paddingS) {
            ReviewStatePill(review: review, findingCount: findingCount, size: .compact)
            Chip(label: [review.engine.label, review.agent, review.model, review.effort].compactMap { $0 }.joined(separator: " · "),
                 color: .blue, size: .compact)
        }
        if review.headSHA != pr.headSHA {
            Label("The PR head moved since this review (\(PullRequestFormatting.shortSHA(review.headSHA)) → \(PullRequestFormatting.shortSHA(pr.headSHA))). Its anchors may be stale; discard it to review the new head.",
                  systemImage: "exclamationmark.triangle")
                .scaledFont(.system(size: 11))
                .foregroundStyle(GitColors.modified)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let url = review.postedURL, review.status == .posted {
            Link("View the posted review ↗", destination: URL(string: url) ?? URL(fileURLWithPath: "/"))
                .scaledFont(.system(size: 11))
        }
        Button {
            onOpen(review)
        } label: {
            HStack { Spacer(); Text(review.status == .posted ? "Open posted review" : "Open review"); Spacer() }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.regular)
    }

    // MARK: New review

    private var pickers: some View {
        Grid(alignment: .leading, horizontalSpacing: AppShellTokens.paddingM, verticalSpacing: AppShellTokens.paddingS) {
            GridRow {
                Text("Engine").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                Picker("Engine", selection: $engine) {
                    ForEach(AgentEngine.allCases) { e in
                        Text(e.label).tag(e)
                    }
                }
                .labelsHidden()
                .onChange(of: engine) { _, _ in model = ""; effort = "" }
            }
            GridRow {
                Text("Agent").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                Picker("Agent", selection: $agent) {
                    Text("plain").tag("")
                    ForEach(presets, id: \.self) { Text($0).tag($0) }
                    if !agent.isEmpty, !presets.contains(agent) {
                        Text("\(agent) (missing)").tag(agent)
                    }
                }
                .labelsHidden()
            }
            GridRow {
                Text("Model").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                Picker("Model", selection: $model) {
                    ForEach([""] + AgentLaunchCatalog.choices(AgentLaunchCatalog.models(engine), keeping: model), id: \.self) { Text($0.isEmpty ? "Default" : $0).tag($0) }
                }
                .labelsHidden()
            }
            GridRow {
                Text("Effort").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                Picker("Effort", selection: $effort) {
                    ForEach([""] + AgentLaunchCatalog.choices(AgentLaunchCatalog.efforts(engine, model: model), keeping: effort), id: \.self) { Text($0.isEmpty ? "Default" : $0).tag($0) }
                }
                .labelsHidden()
            }
        }
        .controlSize(.small)
    }

    private var caption: some View {
        Text("Worktree at refs/pull/\(pr.number)/head. Nothing is posted until you say so.")
            .scaledFont(.system(size: 10))
            .foregroundStyle(AppShellTokens.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var engineAvailability: AgentAvailability? {
        availability.first { $0.engine == engine }
    }

    private var canStart: Bool {
        guard root != nil else { return false }
        return engineAvailability?.isAvailable ?? true
    }

    private var startHelp: String {
        if let reason = engineAvailability?.reason { return reason }
        return "Check out the PR head in a sibling worktree and boot the reviewer there"
    }

    private func start() {
        onStart(engine, agent.isEmpty ? nil : agent, model.isEmpty ? nil : model, effort.isEmpty ? nil : effort)
    }

    /// Presets and engine availability are read on appear, never in `body`
    /// (filesystem + profile stores).
    private func load() {
        guard let root else { presets = []; availability = []; return }
        // The project's own agents plus the bundled ones: `startReview`
        // seeds the review worktree with `DefaultSubagents`, so
        // `orc-pr-reviewer` exists there even when the project never
        // copied it into its `.claude/agents`.
        presets = Array(Set(NewAgentSheet.presetNames(projectRoot: root.cwd) + DefaultSubagents.all.map(\.name))).sorted()
        availability = AgentAvailability.checkAll(for: root)
        if !availability.contains(where: { $0.engine == engine && $0.isAvailable }),
           let first = availability.first(where: \.isAvailable) {
            engine = first.engine
        }
    }
}

#Preview("New review") {
    ReviewSessionBox(root: nil, pr: PullRequestsMockData.open[0], review: nil, findingCount: 0, isStarting: false,
                     onStart: { _, _, _, _ in }, onOpen: { _ in })
        .padding()
        .frame(width: 400)
        .background(AppShellTokens.panelBackground, in: Rectangle())
}

#Preview("Existing review, head moved") {
    var moved = PullRequestsMockData.open[0]
    moved.headSHA = "ffffffff00000000"
    return ReviewSessionBox(root: nil, pr: moved, review: PullRequestsMockData.review, findingCount: 8, isStarting: false,
                            onStart: { _, _, _, _ in }, onOpen: { _ in })
        .padding()
        .frame(width: 400)
        .background(AppShellTokens.panelBackground, in: Rectangle())
}
