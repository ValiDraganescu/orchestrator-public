import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The Knowledge tool window ▸ Analytics: are agents using the knowledge base, and what is it
/// missing? Four numbers, opens and searches per day, and the documents, searches and agents
/// behind them. Everything the operator picks is in `ProjectDocsNavigation`.
///
/// The report is read off main and only while the page shows: when it appears, on Refresh, on
/// another period and on a docs revision. There is no timer.
struct KnowledgeAnalyticsPage: View {
    let projectID: UUID
    let docs: URL
    @ObservedObject var navigation: ProjectDocsNavigation
    let revision: Int
    @Environment(\.knowledgeUsage) private var recorder
    @Environment(\.homeworkReads) private var reads
    @Environment(\.screenIsShown) private var shown
    @Environment(\.textScale) private var scale
    @Environment(\.openDocsLink) private var openDocsLink
    @EnvironmentObject private var store: ProjectDocsStore
    @StateObject private var model: KnowledgeAnalyticsModel
    @State private var refreshes = 0
    @State private var fit = KnowledgeAnalyticsFit.wide

    /// `model` is given only by tests, which watch what the page reads.
    init(projectID: UUID, docs: URL, navigation: ProjectDocsNavigation, revision: Int, model: KnowledgeAnalyticsModel? = nil) {
        self.projectID = projectID
        self.docs = docs
        self.navigation = navigation
        self.revision = revision
        _model = StateObject(wrappedValue: model ?? KnowledgeAnalyticsModel())
    }

    private struct LoadKey: Equatable {
        let revision: Int
        let period: KnowledgeAnalyticsPeriod
        let refreshes: Int
        let shown: Bool
        let hasRecorder: Bool
    }

    private struct ListKey: Equatable {
        let generation: Int
        let picks: KnowledgeAnalyticsModel.Picks
    }

    private var picks: KnowledgeAnalyticsModel.Picks {
        let table = navigation.analyticsTable
        return .init(table: table, problemsOnly: navigation.analyticsProblemsOnly.contains(table),
                     sort: navigation.analyticsSorts[table], extraRows: navigation.analyticsExtraRows[table] ?? 0,
                     nudgeAgent: table == .nudges ? navigation.analyticsNudgeAgent : nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onGeometryChange(for: KnowledgeAnalyticsFit.self) { KnowledgeAnalyticsFit(width: $0.size.width, scale: scale) } action: { fit = $0 }
        .task(id: LoadKey(revision: revision, period: navigation.analyticsPeriod, refreshes: refreshes, shown: shown,
                          hasRecorder: recorder != nil)) {
            // A hidden screen reads nothing; it reads when it shows again.
            guard shown else { return }
            await model.load(recorder: recorder, reads: reads, project: projectID, docs: docs, period: navigation.analyticsPeriod.report)
        }
        .task(id: ListKey(generation: model.generation, picks: picks)) {
            await model.relist(picks)
        }
    }

    /// In the narrowest pane the period takes a row of its own, so the title is never cut.
    @ViewBuilder
    private var header: some View {
        Group {
            if fit == .compact {
                VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
                    HStack(spacing: AppShellTokens.paddingM) {
                        title
                        Spacer(minLength: 0)
                        Button { refreshes += 1 } label: { Image(systemName: "arrow.clockwise") }
                            .controlSize(.small)
                            .disabled(model.isLoading || recorder == nil)
                            .help("Read the latest activity")
                            .accessibilityLabel("Refresh")
                    }
                    period
                }
            } else {
                HStack(spacing: AppShellTokens.paddingM) {
                    title
                    Spacer(minLength: 0)
                    period
                    Button("Refresh") { refreshes += 1 }
                        .controlSize(.small)
                        .disabled(model.isLoading || recorder == nil)
                        .help("Read the latest activity")
                }
            }
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingL)
    }

    private var title: some View {
        Text("Analytics")
            .scaledFont(.system(size: 17, weight: .semibold))
            .lineLimit(1)
    }

    private var period: some View {
        Picker("Period", selection: $navigation.analyticsPeriod) {
            ForEach(KnowledgeAnalyticsPeriod.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    @ViewBuilder
    private var content: some View {
        switch model.content {
        case .loading:
            DocsHint(text: "Reading the activity…")
        case .unavailable:
            notice(title: "Analytics is unavailable",
                   message: "The analytics database could not be opened, so nothing is recorded. The knowledge base works as before.")
        case .ready(let summary) where summary.isEmpty && !model.hasNudges:
            notice(title: "No activity recorded yet",
                   message: "Searches, opens and edits of the knowledge base show here as agents work. "
                       + "Agents started before this version are recorded from their next launch.")
        case .ready(let summary):
            ScrollView {
                VStack(spacing: AppShellTokens.paddingL) {
                    KnowledgeAnalyticsCards(summary: summary, fit: fit) { navigation.showAnalyticsProblems(of: $0) }
                    KnowledgeAnalyticsChart(days: summary.days, peak: summary.dayPeak)
                    KnowledgeAnalyticsTableCard(navigation: navigation, listing: model.listing,
                                                problems: summary.problems.merging([.nudges: model.nudgeListing?.notFollowed ?? 0]) { $1 },
                                                fit: fit, nudges: model.nudgeListing) { slug in
                        openDocsLink(DocsLink(projectID: projectID, path: "\(store.folder(of: projectID))/knowledge/\(slug).md"))
                    }
                    .environment(\.showAgentNudges) { navigation.showAnalyticsNudges(of: $0) }
                }
                .padding(AppShellTokens.paddingXL)
            }
        }
    }

    private func notice(title: String, message: String) -> some View {
        ScrollView {
            KnowledgeAnalyticsNotice(title: title, message: message)
                .padding(AppShellTokens.paddingXL)
        }
    }
}
