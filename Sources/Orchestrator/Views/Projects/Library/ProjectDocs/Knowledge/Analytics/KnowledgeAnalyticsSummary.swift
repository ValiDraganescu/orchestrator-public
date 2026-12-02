import Foundation
import OrchestratorProjectDocs

/// What the Analytics page shows above its tables: the four cards' numbers and the per-day
/// chart. Pure and `Sendable`: made off main from a report, once per report.
struct KnowledgeAnalyticsSummary: Equatable, Sendable {
    struct Day: Equatable, Sendable {
        var opens: Int
        var searches: Int
        /// "12 Nov".
        var label: String
    }

    /// No event and no agent in the period.
    var isEmpty: Bool
    var searches: Int
    /// Tool searches that returned nothing.
    var emptySearches: Int
    var opens: Int
    /// Documents with at least one open, out of `documents`. Both count only documents that
    /// exist now: one used in the period and deleted since has a row in the table and is in neither.
    var openedDocuments: Int
    var documents: Int
    var neverOpened: Int
    /// Agents that edited code, and those of them that read first.
    var editors: Int
    var readFirst: Int
    var didNotRead: Int
    var days: [Day]
    /// The tallest day (opens + searches), at least 1.
    var dayPeak: Int
    /// How many rows each table's "only problems" filter keeps.
    var problems: [KnowledgeAnalyticsTable: Int]

    static func make(_ report: KnowledgeUsageReport, calendar: Calendar = .current, locale: Locale = Locale(identifier: "en_GB")) -> KnowledgeAnalyticsSummary {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateFormat = "d MMM"
        let days = report.days.map { Day(opens: $0.opens, searches: $0.searches, label: formatter.string(from: $0.day)) }
        let existing = report.documents.reduce(0) { $0 + ($1.exists ? 1 : 0) }
        let never = report.documents.reduce(0) { $0 + (KnowledgeAnalyticsListing.isProblem($1) ? 1 : 0) }
        let skipped = report.agents.reduce(0) { $0 + (KnowledgeAnalyticsListing.isProblem($1) ? 1 : 0) }
        return KnowledgeAnalyticsSummary(
            isEmpty: report.isEmpty,
            searches: report.totals.searches,
            emptySearches: report.totals.emptySearches,
            opens: report.totals.opens,
            openedDocuments: existing - never,
            documents: existing,
            neverOpened: never,
            editors: report.totals.agentsThatEditedCode,
            readFirst: report.totals.agentsThatReadFirst,
            didNotRead: max(0, report.totals.agentsThatEditedCode - report.totals.agentsThatReadFirst),
            days: days,
            dayPeak: max(1, days.map { $0.opens + $0.searches }.max() ?? 1),
            problems: [
                .documents: never,
                .searches: report.searches.reduce(0) { $0 + (KnowledgeAnalyticsListing.isProblem($1) ? 1 : 0) },
                .agents: skipped,
            ]
        )
    }
}
