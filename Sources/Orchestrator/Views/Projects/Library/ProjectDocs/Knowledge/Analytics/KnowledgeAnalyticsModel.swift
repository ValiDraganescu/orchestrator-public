import Foundation
import OrchestratorProjectDocs
import SwiftUI

extension EnvironmentValues {
    /// The app's recorder of knowledge base use, which the Analytics page reads its report
    /// from. Nil when the analytics database could not be opened.
    @Entry var knowledgeUsage: KnowledgeUsageRecorder? = nil
    /// The app's homework read lists, which tell whether a nudge's items were read after it.
    /// Nil: every item reads as not read.
    @Entry var homeworkReads: HomeworkReads? = nil
}

/// The Analytics page's state: the report, read and digested off main. It loads only when the
/// page asks (it appears, Refresh, another period, a docs revision): no timer, no polling.
@MainActor
final class KnowledgeAnalyticsModel: ObservableObject {
    enum Content: Equatable {
        case loading
        /// No recorder: the analytics database could not be opened.
        case unavailable
        case ready(KnowledgeAnalyticsSummary)
    }

    /// What `relist` needs from the page.
    struct Picks: Equatable {
        var table: KnowledgeAnalyticsTable
        var problemsOnly: Bool
        var sort: KnowledgeAnalyticsSort?
        var extraRows: Int
        /// The Nudges table's agent.
        var nudgeAgent: KnowledgeAnalyticsAgent? = nil
    }

    @Published private(set) var content: Content = .loading
    /// The table on show; nil until the first report is in.
    @Published private(set) var listing: KnowledgeAnalyticsListing?
    /// The Nudges table, made when it is the table on show; nil until then.
    @Published private(set) var nudgeListing: KnowledgeAnalyticsNudgeListing?
    /// The period has at least one nudge: the page is not "no activity" then.
    @Published private(set) var hasNudges = false
    @Published private(set) var isLoading = false
    /// Goes up with every report, so the page lists again.
    @Published private(set) var generation = 0

    private var report: KnowledgeUsageReport?
    /// The period's nudges, latest first, and each agent's count of them.
    private var nudges: [HomeworkNudgeRow] = []
    private var nudgeCounts: [UUID: KnowledgeAnalyticsNudgeCount] = [:]
    /// When the report was read: what "3 h ago" counts from.
    private var readAt = Date()
    /// How many times the page asked for the report.
    private(set) var loads = 0
    private var lists = 0

    func load(recorder: KnowledgeUsageRecorder?, reads: HomeworkReads? = nil, project: UUID, docs: URL,
              period: KnowledgeUsageReport.Period) async {
        loads += 1
        let load = loads
        guard let recorder else {
            report = nil
            if content != .unavailable { content = .unavailable }
            if isLoading { isLoading = false }
            return
        }
        if !isLoading { isLoading = true }
        let now = Date()
        // The recorder reads on its own queue and builds the report on a global one.
        let report = await recorder.report(project: project, docs: docs, period: period, now: now)
        // The nudges of the same period, read on the recorder's queue and the read list's.
        let nudges = await HomeworkNudgeReport.rows(usage: recorder, reads: reads, project: project, since: period.start(now: now))
        let (summary, counts) = await Task.detached(priority: .userInitiated) {
            (KnowledgeAnalyticsSummary.make(report), KnowledgeAnalyticsNudgeCount.make(nudges))
        }.value
        // A later load (another period, Refresh) owns the page now.
        guard load == loads else { return }
        self.report = report
        self.nudges = nudges
        nudgeCounts = counts
        readAt = now
        isLoading = false
        if hasNudges != !nudges.isEmpty { hasNudges = !nudges.isEmpty }
        if content != .ready(summary) { content = .ready(summary) }
        generation += 1
    }

    /// Filters, sorts and cuts the table on show, off main.
    func relist(_ picks: Picks) async {
        lists += 1
        let list = lists
        guard let report else {
            if listing != nil { listing = nil }
            return
        }
        let now = readAt
        if picks.table == .nudges {
            let nudges = nudges
            let made = await Task.detached(priority: .userInitiated) {
                KnowledgeAnalyticsNudgeListing.make(rows: nudges, agent: picks.nudgeAgent, notFollowedOnly: picks.problemsOnly,
                                                    sort: picks.sort, extraRows: picks.extraRows, now: now)
            }.value
            guard list == lists else { return }
            if nudgeListing != made { nudgeListing = made }
            return
        }
        let counts = nudgeCounts
        let made = await Task.detached(priority: .userInitiated) {
            KnowledgeAnalyticsListing.make(report: report, table: picks.table, problemsOnly: picks.problemsOnly,
                                           sort: picks.sort, extraRows: picks.extraRows, now: now, nudges: counts)
        }.value
        guard list == lists else { return }
        if listing != made { listing = made }
    }
}
