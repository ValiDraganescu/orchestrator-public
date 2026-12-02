import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

extension EnvironmentValues {
    /// Lists one agent's nudges in the Nudges table (the Agents table's Nudges column). Set by
    /// `KnowledgeAnalyticsPage`.
    @Entry var showAgentNudges: (KnowledgeAnalyticsAgent) -> Void = { _ in }
}

/// The Nudges table (feature `homework-check`, D13): the totals line, the column titles, one row
/// per nudge in a `LazyVStack`, a row opening in place to list its items, and Show N more. The
/// rows come filtered, sorted and cut from the model (`KnowledgeAnalyticsNudgeListing`).
struct KnowledgeAnalyticsNudgesTable: View {
    @ObservedObject var navigation: ProjectDocsNavigation
    let listing: KnowledgeAnalyticsNudgeListing?
    let fit: KnowledgeAnalyticsFit
    @Environment(\.textScale) private var scale

    var body: some View {
        if let listing {
            if listing.nudges == 0 {
                empty(listing)
            } else {
                let columns = KnowledgeAnalyticsColumn.columns(of: .nudges, fit: fit)
                VStack(alignment: .leading, spacing: 0) {
                    KnowledgeAnalyticsNudgeTotals(listing: listing, fit: fit) { navigation.analyticsNudgeAgent = nil }
                        .padding(.bottom, AppShellTokens.paddingM)
                    KnowledgeAnalyticsHeaderRow(columns: columns, fit: fit, scale: scale, sort: listing.sort) { column in
                        navigation.cycleAnalyticsSort(of: .nudges, column: column.rawValue, ascendingFirst: column.ascendingFirst)
                    }
                    if listing.rows.isEmpty {
                        message("Every nudge in this period was followed.")
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(listing.rows) { row in
                                KnowledgeAnalyticsNudgeRowView(row: row, columns: columns, fit: fit, scale: scale,
                                                               isOpen: navigation.analyticsOpenNudge == row.id) {
                                    navigation.analyticsOpenNudge = navigation.analyticsOpenNudge == row.id ? nil : row.id
                                }
                            }
                        }
                    }
                    if listing.more > 0 {
                        Button("Show \(listing.more) more of \(listing.total)") {
                            navigation.analyticsExtraRows[.nudges, default: 0] += KnowledgeAnalyticsListing.pageSize
                        }
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.top, AppShellTokens.paddingL)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func empty(_ listing: KnowledgeAnalyticsNudgeListing) -> some View {
        if let agent = listing.agent {
            VStack(spacing: AppShellTokens.paddingM) {
                message("No nudges for \(agent.name) in this period.")
                Button("Show every agent's nudges") { navigation.analyticsNudgeAgent = nil }
                    .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, AppShellTokens.paddingL)
        } else {
            VStack(spacing: AppShellTokens.paddingS) {
                Text("No nudges yet")
                    .scaledFont(.system(size: 14, weight: .semibold))
                Text("The homework check nudges an agent that owns a feature in Discovery, Design or Approval, or a terminal switched "
                     + "to Always On, when it talks about code or documents it hasn't read. Nudges show here.")
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .multilineTextAlignment(.center)
                    // Six lines hold it in the compact pane at Bigger Text.
                    .lineLimit(8)
                    .frame(maxWidth: 440)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .scaledFont(.system(size: 12))
            .foregroundStyle(AppShellTokens.secondaryInk)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
    }
}

/// "38 nudges · 116 items asked · 84 read after (72%)", the agent the table is narrowed to, and
/// what "read after" means.
private struct KnowledgeAnalyticsNudgeTotals: View {
    let listing: KnowledgeAnalyticsNudgeListing
    let fit: KnowledgeAnalyticsFit
    let clearAgent: () -> Void

    var body: some View {
        // The agent's chip takes a line of its own when the totals fill the row, and in the
        // narrowest pane each total does. The last choice never needs more than the pane.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppShellTokens.paddingL) {
                totals(fixed: true)
                info
                chip
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                HStack(spacing: AppShellTokens.paddingL) {
                    totals(fixed: true)
                    info
                }
                chip
            }
            VStack(alignment: .leading, spacing: 2) {
                totals(fixed: false)
                chip
            }
        }
    }

    @ViewBuilder
    private func totals(fixed: Bool) -> some View {
        let share = listing.itemsAsked == 0 ? 0 : Int((100 * Double(listing.readAfter) / Double(listing.itemsAsked)).rounded())
        figure(listing.nudges, listing.nudges == 1 ? "nudge" : "nudges", fixed: fixed)
        figure(listing.itemsAsked, "items asked", fixed: fixed)
        figure(listing.readAfter, "read after (\(share)%)", fixed: fixed)
    }

    @ViewBuilder
    private var chip: some View {
        if let agent = listing.agent {
            HStack(spacing: 4) {
                Text(agent.name)
                    .scaledFont(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button(action: clearAgent) {
                    Image(systemName: "xmark")
                        .scaledFont(.system(size: 8, weight: .bold))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show every agent's nudges")
                .accessibilityLabel("Show every agent's nudges")
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .frame(maxWidth: 320, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var info: some View {
        if fit != .compact {
            Image(systemName: "info.circle")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.tertiaryInk)
                .help("An item counts as read when the agent read the file, or opened the document, after the nudge, in the same conversation.")
        }
    }

    private func figure(_ value: Int, _ label: String, fixed: Bool) -> some View {
        (Text("\(value)").foregroundStyle(Color.primary).fontWeight(.semibold) + Text(" " + label))
            .scaledFont(.system(size: 12))
            .monospacedDigit()
            .foregroundStyle(AppShellTokens.secondaryInk)
            .lineLimit(1)
            .fixedSize(horizontal: fixed, vertical: false)
    }
}

/// One nudge, and under it while open: each item, read or not, and the words that set it off.
/// Its height is fixed (times the text scale), open or closed: a lazy row whose height follows
/// its text is a layout-loop risk (knowledge `diagnosing-a-hang`).
private struct KnowledgeAnalyticsNudgeRowView: View {
    static let rowHeight: CGFloat = 44
    static let itemHeight: CGFloat = 19

    let row: KnowledgeAnalyticsNudgeListing.Row
    let columns: [KnowledgeAnalyticsColumn]
    let fit: KnowledgeAnalyticsFit
    let scale: CGFloat
    let isOpen: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            Button(action: toggle) { cells }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help(isOpen ? "Close" : "Show what it asked to read and what set it off")
            if isOpen { detail }
        }
        .background(isOpen ? Color.primary.opacity(0.04) : Color.clear, in: Rectangle())
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1) }
    }

    private var cells: some View {
        HStack(spacing: KnowledgeAnalyticsRowView.gap) {
            ForEach(columns, id: \.self) { column in
                cell(column).analyticsColumn(column, fit: fit, scale: scale)
            }
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .frame(height: Self.rowHeight * scale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovering && !isOpen ? Color.primary.opacity(0.04) : Color.clear, in: Rectangle())
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func cell(_ column: KnowledgeAnalyticsColumn) -> some View {
        switch column {
        case .nudgeWhen:
            HStack(spacing: 4) {
                caret
                Text(row.when)
                    .scaledFont(.system(size: 12))
                    .monospacedDigit()
                    .lineLimit(1)
            }
        case .nudgeAgent:
            HStack(spacing: 4) {
                if fit == .compact { caret }
                agent
            }
        case .nudgeTrigger:
            Text(row.trigger)
                .scaledFont(.system(size: 12))
                .lineLimit(1)
        case .nudgeAsked:
            // Three chips wide, two in a narrower pane, then "+N".
            let shown = fit == .wide ? 3 : 2
            HStack(spacing: 4) {
                ForEach(Array(row.items.prefix(shown).enumerated()), id: \.offset) { _, item in
                    chip(item.short).help(item.isKnowledge ? "knowledge " + item.name : item.name)
                }
                if row.items.count > shown {
                    Text("+\(row.items.count - shown)")
                        .scaledFont(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                        .layoutPriority(1)
                }
            }
        case .nudgeReadAfter:
            readAfter
        default:
            EmptyView()
        }
    }

    private var caret: some View {
        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
            .scaledFont(.system(size: 8, weight: .bold))
            .foregroundStyle(AppShellTokens.tertiaryInk)
            .frame(width: 9 * scale)
    }

    private var agent: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Text(row.agent)
                    .scaledFont(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(row.agent)
                if row.isGrok {
                    chip("Grok").layoutPriority(1)
                }
            }
            // The narrowest pane drops When and Set off by; this line says them.
            Text(fit == .compact ? "\(row.when) · \(row.feature) · \(row.trigger)" : row.feature)
                .scaledFont(.system(size: 10.5))
                .foregroundStyle(AppShellTokens.tertiaryInk)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    @ViewBuilder
    private var readAfter: some View {
        let text = "\(row.read) of \(row.items.count)"
        if row.notFollowed {
            KnowledgeAnalyticsFlag(text: text, help: "\(row.items.count - row.read) not read after the nudge")
        } else {
            HStack(spacing: 6) {
                if fit != .compact {
                    Capsule().fill(Color.accentColor.opacity(0.55)).frame(width: 32, height: 4)
                }
                Text(text)
                    .scaledFont(.system(size: 12))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .help("Everything it asked for was read after the nudge")
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(row.items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: AppShellTokens.paddingS) {
                    Text(item.read ? "read" : "not read")
                        .scaledFont(.system(size: 11, weight: .semibold))
                        .foregroundStyle(item.read ? AppShellTokens.selectedInk : Color.orange.asText)
                        .lineLimit(1)
                        .frame(width: 56 * scale, alignment: .leading)
                    Text((item.isKnowledge ? "knowledge " : "") + item.name)
                        .scaledFont(.system(size: 11.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(item.name)
                }
                .frame(height: Self.itemHeight * scale, alignment: .leading)
            }
            Text("\(row.trigger): \u{201C}\(row.excerpt)\u{201D}")
                .scaledFont(.system(size: 11.5))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .lineLimit(2)
                .truncationMode(.tail)
                .help(row.excerpt)
                .frame(height: Self.quoteHeight * scale, alignment: .topLeading)
                .padding(.top, 4 * scale)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, AppShellTokens.paddingM + 13 * scale)
        .padding(.trailing, AppShellTokens.paddingM)
        .padding(.bottom, 10 * scale)
    }

    static let quoteHeight: CGFloat = 32

    private func chip(_ text: String) -> some View {
        Text(text)
            .scaledFont(.system(size: 10.5))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// The Agents table's Nudges cell: the count, which lists the agent's nudges, and how many of
/// them left an item unread ("3 · 1 not followed"; "3 · 1" in the narrowest pane).
struct KnowledgeAnalyticsNudgesCell: View {
    let count: KnowledgeAnalyticsNudgeCount
    let agent: KnowledgeAnalyticsAgent
    let compact: Bool
    @Environment(\.showAgentNudges) private var show

    var body: some View {
        HStack(spacing: 5) {
            Button { show(agent) } label: {
                Text("\(count.nudges)")
                    .scaledFont(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(AppShellTokens.selectedInk)
                    .underline()
                    .lineLimit(1)
                    .fixedSize()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show this agent's nudges")
            if count.notFollowed > 0 {
                KnowledgeAnalyticsFlag(text: compact ? "\(count.notFollowed)" : "\(count.notFollowed) not followed",
                                       help: "Nudges with an item left unread") { show(agent) }
            }
        }
    }
}
