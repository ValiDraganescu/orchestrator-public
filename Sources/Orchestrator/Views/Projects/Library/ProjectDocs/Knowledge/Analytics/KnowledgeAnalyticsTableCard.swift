import OrchestratorProjectDocs
import OrchestratorUI
import AppKit
import SwiftUI

/// The card under the chart: Documents · Searches · Agents, the "only problems" toggle with its
/// count, the table on show and "Show 10 more". The rows come filtered, sorted and cut from the
/// model (`KnowledgeAnalyticsListing`): nothing is sorted here.
struct KnowledgeAnalyticsTableCard: View {
    @ObservedObject var navigation: ProjectDocsNavigation
    let listing: KnowledgeAnalyticsListing?
    /// How many rows each table's toggle keeps.
    let problems: [KnowledgeAnalyticsTable: Int]
    let fit: KnowledgeAnalyticsFit
    /// The Nudges table, drawn in place of the rows while it is the table picked.
    var nudges: KnowledgeAnalyticsNudgeListing? = nil
    /// Opens a document of the knowledge base.
    let open: (String) -> Void
    @Environment(\.textScale) private var scale

    private var table: KnowledgeAnalyticsTable { navigation.analyticsTable }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            controls
                .padding(.bottom, AppShellTokens.paddingM)
            // While the listing of a table just picked is being made, the last one stays on show.
            if table == .nudges {
                KnowledgeAnalyticsNudgesTable(navigation: navigation, listing: nudges, fit: fit)
            } else if let listing {
                let columns = KnowledgeAnalyticsColumn.columns(of: listing.table, fit: fit)
                if listing.rows.isEmpty {
                    Text("Nothing here in this period.")
                        .scaledFont(.system(size: 12))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 44)
                } else {
                    KnowledgeAnalyticsHeaderRow(columns: columns, fit: fit, scale: scale, sort: listing.sort) { column in
                        navigation.cycleAnalyticsSort(of: listing.table, column: column.rawValue, ascendingFirst: column.ascendingFirst)
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(listing.rows) { row in
                            KnowledgeAnalyticsRowView(row: row, columns: columns, fit: fit, scale: scale, open: open)
                        }
                    }
                    if listing.more > 0 {
                        Button("Show \(listing.more) more of \(listing.total)") {
                            navigation.analyticsExtraRows[listing.table, default: 0] += KnowledgeAnalyticsListing.pageSize
                        }
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.top, AppShellTokens.paddingL)
                    }
                }
            }
        }
        .padding(AppShellTokens.paddingL)
        .frame(maxWidth: .infinity, alignment: .leading)
        .analyticsCard()
    }

    @ViewBuilder
    private var controls: some View {
        if fit == .compact {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
                picker
                toggle
            }
        } else {
            HStack(spacing: AppShellTokens.paddingM) {
                picker
                Spacer(minLength: 0)
                toggle
            }
        }
    }

    /// Four segments are wider than the narrowest pane: there it is a pop-up.
    @ViewBuilder
    private var picker: some View {
        let picker = Picker("Table", selection: $navigation.analyticsTable) {
            ForEach(KnowledgeAnalyticsTable.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
        if fit == .compact { picker.pickerStyle(.menu) } else { picker.pickerStyle(.segmented) }
    }

    private var toggle: some View {
        let isOn = navigation.analyticsProblemsOnly.contains(table)
        let label = table.problemsLabel
        return Button {
            if isOn { navigation.analyticsProblemsOnly.remove(table) } else { navigation.analyticsProblemsOnly.insert(table) }
            navigation.analyticsExtraRows[table] = nil
        } label: {
            Text("\(label) \(problems[table] ?? 0)")
                .scaledFont(.system(size: 11, weight: isOn ? .semibold : .regular))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(isOn ? Color.orange.asText : AppShellTokens.secondaryInk)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(isOn ? Color.orange.opacity(0.16) : Color.clear, in: Capsule(style: .circular))
                .overlay(Capsule(style: .circular).strokeBorder(isOn ? Color.clear : Color.primary.opacity(0.18), lineWidth: 1))
                .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(.plain)
        .help(table.problemsHelp)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The column titles. A click sorts, a second flips the order, a third returns to the report's order.
struct KnowledgeAnalyticsHeaderRow: View {
    let columns: [KnowledgeAnalyticsColumn]
    let fit: KnowledgeAnalyticsFit
    let scale: CGFloat
    let sort: KnowledgeAnalyticsSort?
    let pick: (KnowledgeAnalyticsColumn) -> Void

    var body: some View {
        HStack(spacing: KnowledgeAnalyticsRowView.gap) {
            ForEach(columns, id: \.self) { column in
                let sorted = sort?.column == column.rawValue
                Button { pick(column) } label: {
                    HStack(spacing: 3) {
                        Text(column.title)
                            .scaledFont(.system(size: 11, weight: .semibold))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .lineLimit(1)
                        if sorted {
                            Image(systemName: sort?.ascending == true ? "chevron.up" : "chevron.down")
                                .scaledFont(.system(size: 8, weight: .bold))
                                .foregroundStyle(AppShellTokens.selectedInk)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(sorted ? "Sorted by \(column.title.lowercased()). Click to change the order." : "Sort by \(column.title.lowercased())")
                .analyticsColumn(column, fit: fit, scale: scale)
            }
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.vertical, AppShellTokens.paddingS)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1) }
    }
}

extension View {
    /// A search's query can be selected and copied (its row opens nothing, so a drag selects).
    @ViewBuilder
    func selectableWhen(_ on: Bool) -> some View {
        if on { textSelection(.enabled) } else { self }
    }

    /// The column's width (scaled with the text) and side; a column without a width takes the rest.
    @ViewBuilder
    func analyticsColumn(_ column: KnowledgeAnalyticsColumn, fit: KnowledgeAnalyticsFit, scale: CGFloat) -> some View {
        if let width = column.width(fit) {
            frame(width: width * scale, alignment: column.isLeading ? .leading : .trailing)
        } else {
            frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// One row of a table. A document's row opens the document.
struct KnowledgeAnalyticsRowView: View {
    static let gap: CGFloat = 12

    let row: KnowledgeAnalyticsRow
    let columns: [KnowledgeAnalyticsColumn]
    let fit: KnowledgeAnalyticsFit
    let scale: CGFloat
    let open: (String) -> Void
    @State private var hovering = false

    var body: some View {
        if let slug = row.slug {
            Button { open(slug) } label: { cells }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help("Open \(slug).md")
        } else {
            cells
        }
    }

    private var cells: some View {
        HStack(spacing: Self.gap) {
            ForEach(columns, id: \.self) { column in
                cell(row.cells[column] ?? .dash(help: nil), compact: fit == .compact)
                    .analyticsColumn(column, fit: fit, scale: scale)
            }
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovering ? Color.primary.opacity(0.04) : Color.clear, in: Rectangle())
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1) }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func cell(_ cell: KnowledgeAnalyticsCell, compact: Bool) -> some View {
        switch cell {
        case .title(let text, let sub, let mono):
            VStack(alignment: .leading, spacing: 1) {
                Text(text)
                    .scaledFont(.system(size: 12, design: mono ? .monospaced : .default))
                    .foregroundStyle(row.isDim ? AppShellTokens.secondaryInk : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(text)
                    .selectableWhen(mono)
                if let sub = compact ? (row.compactSub ?? sub) : sub {
                    Text(sub)
                        .scaledFont(.system(size: 10.5))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .contextMenu {
                Button(mono ? "Copy Search" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
        case .text(let text):
            number(text)
        case .dash(let help):
            Text("—")
                .scaledFont(.system(size: 12))
                .foregroundStyle(AppShellTokens.tertiaryInk)
                .help(help ?? "")
        case .bar(let text, let fraction):
            HStack(spacing: 6) {
                if !compact {
                    Capsule()
                        .fill(Color.accentColor.opacity(0.55))
                        .frame(width: max(3, 44 * fraction), height: 4)
                }
                number(text)
            }
        case .flag(let text, let help, let note):
            HStack(spacing: 5) {
                if let note {
                    Text(note)
                        .scaledFont(.system(size: 10.5))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                        .lineLimit(1)
                }
                KnowledgeAnalyticsFlag(text: text, help: help)
            }
            .help(help)
        case .nudges(let count, let agent):
            KnowledgeAnalyticsNudgesCell(count: count, agent: agent, compact: compact)
        case .chips(let slugs, let more):
            HStack(spacing: 4) {
                ForEach(slugs, id: \.self) { slug in
                    Text(slug)
                        .scaledFont(.system(size: 10.5))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .help(slug)
                }
                if more > 0 {
                    Text("+\(more)")
                        .scaledFont(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                        .layoutPriority(1)
                }
            }
        }
    }

    private func number(_ text: String) -> some View {
        Text(text)
            .scaledFont(.system(size: 12))
            .monospacedDigit()
            .foregroundStyle(row.isDim ? AppShellTokens.secondaryInk : Color.primary)
            .lineLimit(1)
    }
}
