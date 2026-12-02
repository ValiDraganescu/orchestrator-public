import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The table's column titles. ID and Severity sort: a click sorts, a second flips the order, a
/// third goes back to the file's order.
struct IssueColumnHeader: View {
    let columns: [IssueColumn]
    @Binding var sort: IssueSort

    var body: some View {
        HStack(spacing: IssueColumn.gap) {
            ForEach(columns, id: \.self) { column in
                switch column {
                case .id:
                    sortable(column, first: .idAscending, second: .idDescending)
                        .frame(width: column.width, alignment: .leading)
                case .severity:
                    sortable(column, first: .severityDescending, second: .severityAscending)
                        .frame(width: column.width, alignment: .leading)
                case .title:
                    label(column.title).frame(maxWidth: .infinity, alignment: .leading)
                default:
                    label(column.title).frame(width: column.width, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, IssueColumn.inset)
        .padding(.vertical, AppShellTokens.paddingS)
        .background(AppShellTokens.panelBackground, in: Rectangle())
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1) }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .scaledFont(.system(size: 11, weight: .semibold))
            .foregroundStyle(AppShellTokens.secondaryInk)
            .lineLimit(1)
    }

    private func sortable(_ column: IssueColumn, first: IssueSort, second: IssueSort) -> some View {
        Button {
            sort = sort == first ? second : (sort == second ? .table : first)
        } label: {
            HStack(spacing: 3) {
                label(column.title)
                if sort == first || sort == second {
                    // Up for A→Z and for Note→Major; down for the reverse.
                    Image(systemName: sort == .idAscending || sort == .severityAscending ? "chevron.up" : "chevron.down")
                        .scaledFont(.system(size: 8, weight: .bold))
                        .foregroundStyle(AppShellTokens.selectedInk)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(sort == first || sort == second ? "Sorted by \(column.title.lowercased()). Click to change the order."
            : "Sort by \(column.title.lowercased())")
    }
}

/// One row of the table. Every row has the same height, whatever its title, area or tags
/// (`IssueColumn.rowHeight`, times the text scale): rows whose height followed their content (two-line
/// titles, tags wrapping onto several lines) kept the lazy table re-placing them, and on
/// 2026-11-16 that froze the app for good (the main thread relaid the table out forever).
/// Each cell is one line; a cut title or area shows whole in its tooltip, tags that don't fit in a "+N".
struct IssueRowView: View {
    let row: IssueRow
    let columns: [IssueColumn]
    let isSelected: Bool
    let select: () -> Void
    @Environment(\.textScale) private var scale
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            HStack(alignment: .center, spacing: IssueColumn.gap) {
                ForEach(columns, id: \.self) { column in
                    cell(column)
                }
            }
            .padding(.horizontal, IssueColumn.inset)
            .frame(maxWidth: .infinity, minHeight: IssueColumn.rowHeight * scale, maxHeight: IssueColumn.rowHeight * scale,
                   alignment: .leading)
            .clipped()
            .background(isSelected ? Color.accentColor.opacity(0.16) : (hovering ? Color.primary.opacity(0.04) : Color.clear),
                        in: Rectangle())
            .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    @ViewBuilder
    private func cell(_ column: IssueColumn) -> some View {
        switch column {
        case .id:
            Text(row.id)
                .scaledFont(.system(size: 11, design: .monospaced))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(row.id)
                .frame(width: column.width, alignment: .leading)
        case .title:
            Text(row.title.isEmpty ? row.id : row.title)
                .scaledFont(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(row.title.isEmpty ? row.id : row.title)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .severity:
            Group {
                if row.severity.isEmpty {
                    Text("—").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.tertiaryInk)
                } else {
                    Chip(label: row.severity, color: IssuesStyle.color(severity: row.severity))
                }
            }
            .frame(width: column.width, alignment: .leading)
        case .area:
            Text(row.area)
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(row.area)
                .frame(width: column.width, alignment: .leading)
        case .state:
            IssueStateLabel(state: row.state)
                .frame(width: column.width, alignment: .leading)
        case .tags:
            IssueTagChips(tags: row.tags)
                .frame(width: column.width, alignment: .leading)
                .clipped()
        }
    }
}

/// A row's state: a dot in its colour and the word.
struct IssueStateLabel: View {
    let state: String

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(IssuesStyle.color(state: state))
                .frame(width: 6, height: 6)
            Text(state.isEmpty ? "—" : state)
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .lineLimit(1)
        }
    }
}
