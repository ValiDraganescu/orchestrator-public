import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The four numbers of the Analytics page: searches, opens, read before editing, never opened.
/// A warm flag under a number opens the table that lists what it counts.
struct KnowledgeAnalyticsCards: View {
    let summary: KnowledgeAnalyticsSummary
    let fit: KnowledgeAnalyticsFit
    /// Shows a table with only its problems.
    let show: (KnowledgeAnalyticsTable) -> Void

    var body: some View {
        if fit == .wide {
            HStack(spacing: AppShellTokens.paddingL) {
                searches
                opens
                readFirst
                neverOpened
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(spacing: AppShellTokens.paddingL) {
                HStack(spacing: AppShellTokens.paddingL) {
                    searches
                    opens
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: AppShellTokens.paddingL) {
                    readFirst
                    neverOpened
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var searches: some View {
        KnowledgeAnalyticsCard(label: "Searches", value: "\(summary.searches)", unit: nil, showsInfo: fit != .compact,
                               help: "Searches agents ran in the knowledge base: docs_kb_search, or Grep, rg and the like inside the knowledge folder.") {
            if summary.emptySearches > 0 {
                KnowledgeAnalyticsFlag(text: "\(summary.emptySearches) found nothing", help: "Show the queries that are still unanswered: their latest search found nothing") { show(.searches) }
            } else {
                note("all found something")
            }
        }
    }

    private var opens: some View {
        KnowledgeAnalyticsCard(label: "Opens", value: "\(summary.opens)", unit: nil, showsInfo: fit != .compact,
                               help: "Documents agents opened: docs_kb_show, or reading the file.") {
            note("\(summary.openedDocuments) of \(summary.documents) documents")
        }
    }

    private var readFirst: some View {
        KnowledgeAnalyticsCard(label: "Read before editing", value: "\(summary.readFirst)", unit: "of \(summary.editors) agents", showsInfo: fit != .compact,
                               help: "Agents that searched or opened a document before their first code edit, out of the agents that edited code. "
                                   + "The index in the launch prompt is not counted as reading.") {
            KnowledgeAnalyticsTrack(fraction: summary.editors == 0 ? 0 : Double(summary.readFirst) / Double(summary.editors))
            if summary.didNotRead > 0 {
                KnowledgeAnalyticsFlag(text: "\(summary.didNotRead) did not", help: "Show the agents that edited without reading") { show(.agents) }
            }
        }
    }

    private var neverOpened: some View {
        KnowledgeAnalyticsCard(label: "Never opened", value: "\(summary.neverOpened)", unit: "of \(summary.documents)", showsInfo: fit != .compact,
                               help: "Documents no agent opened in this period. Link them from related documents, or retire them.") {
            if summary.neverOpened > 0 {
                KnowledgeAnalyticsFlag(text: "show", help: "Show the documents never opened") { show(.documents) }
            } else {
                note("every document was read")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .scaledFont(.system(size: 12))
            .monospacedDigit()
            .foregroundStyle(AppShellTokens.secondaryInk)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One card: a label with its explanation as a tooltip, the number, and a line under it.
private struct KnowledgeAnalyticsCard<Footer: View>: View {
    let label: String
    let value: String
    let unit: String?
    /// The "i" beside the label; the narrowest cards have no room for it (the tooltip stays).
    var showsInfo = true
    let help: String
    @ViewBuilder var footer: () -> Footer
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(label)
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if showsInfo {
                    Image(systemName: "info.circle")
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                }
            }
            .help(help)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value)
                    .scaledFont(.system(size: 26, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .layoutPriority(1)
                if let unit {
                    Text(unit)
                        .scaledFont(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            HStack(spacing: AppShellTokens.paddingS) { footer() }
                .frame(minHeight: 20 * scale)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, AppShellTokens.paddingL)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .analyticsCard()
        .accessibilityElement(children: .combine)
    }
}

/// A slim track: the share of agents that read first.
private struct KnowledgeAnalyticsTrack: View {
    let fraction: Double

    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(0.1))
            .frame(height: 4)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: proxy.size.width * min(max(fraction, 0), 1))
                }
            }
            .frame(minWidth: 12, maxWidth: .infinity)
    }
}
