import SwiftUI
import OrchestratorCore
import OrchestratorSyntax
import OrchestratorUI

/// The file viewer's CSV / TSV preview: the text as a table (`CSVTableView`)
/// under a filter field. It parses off the main actor, again 150ms after
/// typing pauses, so beside the editor it follows the text live; with `sync`
/// it also follows the editor's scroll. Double-clicking a row number shows
/// it in the editor (`showLine`); an edited cell is spliced into the text in
/// place (`CSVTable.replacingCell`) and handed to `onEdit`; so are the
/// find bar's replacements (`CSVTableFinder`).
struct CSVPreview: View {
    let text: String
    let path: String
    var sync: PreviewScrollSync?
    var find: FindSession?
    @Binding var info: String?
    let showLine: (Int) -> Void
    /// The open file's undo stack, for ⌘Z in the table.
    var undoManager: UndoManager?
    /// False: the table is read-only.
    var isEditable = true
    /// The whole text after a cell edit (or a replace), and the undo name.
    let onEdit: (_ text: String, _ actionName: String) -> Void

    @State private var table: CSVTable?
    /// The text `table` was parsed from.
    @State private var parsedFrom: String?
    @State private var filter = ""
    /// The rows the filter keeps, in file order; nil while it's empty.
    @State private var matches: [Int]?
    @Environment(\.textScale) private var textScale

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            Divider()
            if let table {
                if table.header.isEmpty {
                    EmptyState(icon: "tablecells", iconSize: 32, iconColor: Color.secondary.opacity(0.5), title: "Empty file")
                } else {
                    CSVTableView(table: table, matches: matches, fontSize: 12 * textScale, sync: sync, find: find, undoManager: undoManager, isEditable: isEditable, onOpenRow: { row in
                        showLine(table.rowLines[row])
                    }, onEditCell: edit, onEditCells: editCells)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: text.hashValue) { await parse() }
        .task(id: "\(filter)#\(table?.rows.count ?? -1)#\(text.hashValue)") { await applyFilter() }
    }

    private var filterBar: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            Image(systemName: "line.3.horizontal.decrease")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
            TextField("Filter rows", text: $filter)
                .textFieldStyle(.plain)
                .scaledFont(.system(size: 12))
            if !filter.isEmpty {
                Button { filter = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                .buttonStyle(.plain)
                .help("Clear the filter")
            }
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingS)
    }

    private func parse() async {
        // Typing: coalesce a burst of keystrokes into one parse.
        if table != nil { try? await Task.sleep(nanoseconds: 150_000_000) }
        guard !Task.isCancelled else { return }
        let text = text
        let delimiter = CSVTable.delimiter(forPath: path)
        let parsed = await Task.detached(priority: .userInitiated) { CSVTable.parse(text, delimiter: delimiter) }.value
        guard !Task.isCancelled else { return }
        table = parsed
        parsedFrom = text
        updateInfo()
    }

    /// Splices the cell into the current text. The table's offsets must be
    /// the text's own, so text typed since the last parse is parsed first.
    private func edit(row: Int, column: Int, value: String) {
        let current = text
        guard let base = currentTable(), row < base.rows.count,
              let updated = base.replacingCell(row: row, column: column, with: value, in: current) else { return NSSound.beep() }
        onEdit(updated, "Edit Cell")
    }

    private func editCells(_ edits: [(row: Int, column: Int, value: String)], actionName: String) {
        let current = text
        guard let base = currentTable(), edits.allSatisfy({ $0.row < base.rows.count }),
              let updated = base.replacingCells(edits, in: current) else { return NSSound.beep() }
        onEdit(updated, actionName)
    }

    private func currentTable() -> CSVTable? {
        parsedFrom == text ? table : CSVTable.parse(text, delimiter: CSVTable.delimiter(forPath: path))
    }

    private func applyFilter() async {
        let needle = filter.trimmingCharacters(in: .whitespaces)
        guard let table, !needle.isEmpty else {
            matches = nil
            updateInfo()
            return
        }
        try? await Task.sleep(nanoseconds: 80_000_000)
        guard !Task.isCancelled else { return }
        let kept = await Task.detached(priority: .userInitiated) {
            table.rows.indices.filter { row in
                table.rows[row].contains { $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            }
        }.value
        guard !Task.isCancelled else { return }
        matches = kept
        updateInfo()
    }

    private func updateInfo() {
        guard let table else { return info = nil }
        let rows = table.rows.count
        let shown = matches.map { "\($0.count) of \(rows) rows" } ?? "\(rows) \(rows == 1 ? "row" : "rows")"
        let columns = "\(table.columnCount) \(table.columnCount == 1 ? "column" : "columns")"
        let bytes = MediaPreview.byteSize(text.utf8.count)
        info = [shown, columns, Self.delimiterName(table.delimiter), bytes].joined(separator: " · ")
    }

    private static func delimiterName(_ delimiter: Character) -> String {
        switch delimiter {
        case "\t": return "tab-separated"
        case ";": return "semicolon-separated"
        case "|": return "pipe-separated"
        default: return "comma-separated"
        }
    }
}
