import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorShared
import OrchestratorSyntax

/// A `CSVTable` in an `NSTableView`: a row-number gutter, one column per
/// field named by the header row, cells on one line (the full value in the
/// tooltip). Numeric columns align right and sort as numbers; click a
/// header to sort, again to reverse. Rows select; ⌘C copies them
/// tab-separated (what spreadsheets paste). With `sync`, the editor's top
/// line scrolls its row to the top.
///
/// Cells edit as in a spreadsheet: double-click (or Return / F2 on a
/// selected row) opens an editor over the cell; Return saves, Shift- or
/// Option-Return adds a line break, Tab / Shift-Tab save and move to the
/// next / previous cell, Esc cancels. `onEditCell` gets the source row,
/// the column and the new value. Double-click the row number to show the
/// row in the text editor; ⌘-click a cell holding a web address opens it.
/// ⌘F finds cell by cell (`CSVTableFinder`).
struct CSVTableView: NSViewRepresentable {
    let table: CSVTable
    /// The rows to show, in file order; nil for all.
    let matches: [Int]?
    let fontSize: CGFloat
    var sync: PreviewScrollSync?
    var find: FindSession?
    /// The open file's undo stack (`EditorDocument.undoManager`).
    var undoManager: UndoManager?
    /// False: cells can't be edited and Replace doesn't apply.
    var isEditable = true
    let onOpenRow: (Int) -> Void
    let onEditCell: (_ row: Int, _ column: Int, _ value: String) -> Void
    /// Replace / Replace All: several cells, one undo step named `actionName`.
    let onEditCells: (_ edits: [(row: Int, column: Int, value: String)], _ actionName: String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let tableView = CSVNSTableView()
        tableView.coordinator = context.coordinator
        tableView.ownUndo = undoManager
        tableView.style = .plain
        tableView.backgroundColor = SyntaxTheme.background
        tableView.gridStyleMask = [.solidVerticalGridLineMask]
        tableView.gridColor = NSColor.white.withAlphaComponent(0.06)
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        tableView.target = context.coordinator
        tableView.doubleAction = #selector(Coordinator.doubleClicked(_:))
        tableView.menu = context.coordinator.makeMenu()

        let scrollView = NSScrollView()
        scrollView.drawsBackground = true
        scrollView.backgroundColor = SyntaxTheme.background
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = tableView
        context.coordinator.tableView = tableView
        context.coordinator.update(self)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        (scrollView.documentView as? CSVNSTableView)?.ownUndo = undoManager
        context.coordinator.update(self)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
        weak var tableView: NSTableView?
        private var parent: CSVTableView?
        private(set) var table = CSVTable.parse("")
        private var matches: [Int]?
        /// Table row → `table.rows` index, filtered and sorted.
        private(set) var order: [Int] = []
        private var numeric: [Bool] = []
        private var fontSize: CGFloat = 0
        private var font = NSFont.systemFont(ofSize: 12)
        private var numberFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        private weak var sync: PreviewScrollSync?
        /// The cell being edited and its editor, over the cell.
        private var editing: (row: Int, column: Int, field: NSTextField)?
        private var cancelEdit = false
        /// An update that arrived while editing waits for it to end.
        private var deferredUpdate = false
        /// The table from before the last edit: until the edited text's
        /// parse arrives, updates still carrying it are ignored, so the old
        /// value doesn't flash back.
        private var beforeEdit: CSVTable?
        private(set) lazy var finder = CSVTableFinder(coordinator: self)

        private static let gutterID = NSUserInterfaceItemIdentifier("csv.gutter")

        func update(_ view: CSVTableView) {
            parent = view
            if let find = view.find {
                finder.session = find
                find.register(finder, for: .rendered)
                (tableView as? CSVNSTableView)?.findSession = find
            }
            if editing != nil {
                deferredUpdate = true
                return
            }
            if let beforeEdit {
                if view.table == beforeEdit, view.fontSize == fontSize { return }
                self.beforeEdit = nil
            }
            if view.sync !== sync {
                sync?.listener = nil
                sync = view.sync
                sync?.listener = { [weak self] line in self?.scroll(toLine: line) }
            }
            let fontChanged = view.fontSize != fontSize
            if fontChanged {
                fontSize = view.fontSize
                font = NSFont.systemFont(ofSize: view.fontSize)
                numberFont = NSFont.monospacedDigitSystemFont(ofSize: view.fontSize, weight: .regular)
                tableView?.rowHeight = ceil(view.fontSize * 1.75)
            }
            let shapeChanged = view.table.header != table.header || view.table.columnCount != table.columnCount
            let changed = view.table != table || view.matches != matches
            guard changed || fontChanged else { return }
            table = view.table
            matches = view.matches
            if shapeChanged || fontChanged { rebuildColumns() }
            if changed { numeric = (0..<table.columnCount).map { table.isNumeric(column: $0) } }
            reorder()
            tableView?.reloadData()
            if let sync, matches == nil { scroll(toLine: sync.line) }
            finder.contentDidChange()
        }

        func detach() {
            sync?.listener = nil
        }

        // MARK: Columns

        private func rebuildColumns() {
            guard let tableView else { return }
            let keptSort = tableView.sortDescriptors
            for column in tableView.tableColumns { tableView.removeTableColumn(column) }

            let gutter = NSTableColumn(identifier: Self.gutterID)
            gutter.title = ""
            gutter.width = max(32, measure(String(table.rows.count), font: numberFont) + 16)
            gutter.minWidth = 24
            gutter.resizingMask = []
            tableView.addTableColumn(gutter)

            let sample = table.rows.prefix(300)
            for index in 0..<table.columnCount {
                let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("\(index)"))
                let name = index < table.header.count ? table.header[index] : ""
                column.title = name.isEmpty ? "Column \(index + 1)" : name
                column.headerToolTip = column.title
                column.sortDescriptorPrototype = NSSortDescriptor(key: "\(index)", ascending: true)
                let widest = sample.reduce(measure(column.title, font: .boldSystemFont(ofSize: fontSize)) + 18) { width, row in
                    index < row.count ? max(width, measure(row[index], font: font)) : width
                }
                column.width = min(max(widest + 14, 48), 360)
                column.minWidth = 32
                tableView.addTableColumn(column)
            }
            // A sort survives a reload while its column still exists.
            tableView.sortDescriptors = keptSort.filter { ($0.key.flatMap(Int.init) ?? .max) < table.columnCount }
        }

        private func measure(_ text: String, font: NSFont) -> CGFloat {
            // Long values are capped by the column limit anyway.
            ceil((String(text.prefix(80)) as NSString).size(withAttributes: [.font: font]).width)
        }

        // MARK: Order

        private func reorder() {
            var rows = matches ?? Array(table.rows.indices)
            if let descriptor = tableView?.sortDescriptors.first, let key = descriptor.key, let column = Int(key), column < table.columnCount {
                let asNumbers = column < numeric.count && numeric[column]
                let table = table
                rows.sort { a, b in
                    let x = table.value(row: a, column: column), y = table.value(row: b, column: column)
                    let ascending: Bool
                    if asNumbers {
                        // Empty cells sort last either way.
                        let dx = Double(x.trimmingCharacters(in: .whitespaces)), dy = Double(y.trimmingCharacters(in: .whitespaces))
                        switch (dx, dy) {
                        case let (dx?, dy?): if dx == dy { return a < b }; ascending = dx < dy
                        case (nil, nil): return a < b
                        case (nil, _): return false
                        case (_, nil): return true
                        }
                    } else {
                        let result = x.localizedStandardCompare(y)
                        if result == .orderedSame { return a < b }
                        ascending = result == .orderedAscending
                    }
                    return descriptor.ascending ? ascending : !ascending
                }
            }
            order = rows
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            reorder()
            tableView.reloadData()
            finder.contentDidChange()
        }

        func tableViewColumnDidMove(_ notification: Notification) {
            finder.contentDidChange()
        }

        // MARK: Data

        func numberOfRows(in tableView: NSTableView) -> Int { order.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, row < order.count else { return nil }
            let source = order[row]
            let identifier = tableColumn.identifier
            let field = (tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTextField) ?? Self.makeField(identifier)
            if identifier == Self.gutterID {
                field.stringValue = String(source + 1)
                field.font = numberFont
                field.textColor = SyntaxTheme.gutterText
                field.alignment = .right
                field.toolTip = "Line \(table.rowLines[source])"
                return field
            }
            let column = Int(identifier.rawValue) ?? 0
            let value = table.value(row: source, column: column)
            let isNumber = column < numeric.count && numeric[column]
            let multiline = value.contains { (ch: Character) in ch.isNewline }
            // One line: a value's own line breaks show as ⏎.
            let shown = multiline ? Self.oneLine(value) : value
            field.font = isNumber ? numberFont : font
            field.textColor = isNumber ? SyntaxTheme.orange : SyntaxTheme.text
            field.alignment = isNumber ? .right : .left
            let found = finder.highlights(source: source, column: column)
            if found.isEmpty {
                field.stringValue = shown
            } else {
                let attributed = NSMutableAttributedString(string: shown, attributes: [
                    .font: isNumber ? numberFont : font, .foregroundColor: isNumber ? SyntaxTheme.orange : SyntaxTheme.text,
                ])
                let length = (shown as NSString).length
                for (range, current) in found {
                    let mapped = multiline ? Self.oneLineRange(range, in: value) : range
                    guard NSMaxRange(mapped) <= length else { continue }
                    attributed.addAttribute(.backgroundColor, value: current ? FindColors.current : FindColors.match, range: mapped)
                    if current { attributed.addAttribute(.foregroundColor, value: FindColors.currentText, range: mapped) }
                }
                field.attributedStringValue = attributed
            }
            field.toolTip = value.count > 24 || multiline ? value : nil
            return field
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let view = (tableView.makeView(withIdentifier: CSVRowView.identifier, owner: nil) as? CSVRowView) ?? CSVRowView()
            view.identifier = CSVRowView.identifier
            view.isOdd = row % 2 == 1
            return view
        }

        /// A value's line breaks as ⏎ (`\r\n` is one).
        static func oneLine(_ value: String) -> String {
            value.replacingOccurrences(of: "\r\n", with: "⏎").replacingOccurrences(of: "\n", with: "⏎").replacingOccurrences(of: "\r", with: "⏎")
        }

        /// A range in the value, in `oneLine(value)`: each `\r\n` before or
        /// inside it is one character shorter there.
        static func oneLineRange(_ range: NSRange, in value: String) -> NSRange {
            let ns = value as NSString
            var before = 0, inside = 0
            var search = NSRange(location: 0, length: min(NSMaxRange(range), ns.length))
            while true {
                let found = ns.range(of: "\r\n", options: .literal, range: search)
                guard found.location != NSNotFound else { break }
                if found.location + 1 < range.location { before += 1 } else if found.location + 1 < NSMaxRange(range) { inside += 1 }
                search = NSRange(location: NSMaxRange(found), length: max(0, search.upperBound - NSMaxRange(found)))
            }
            return NSRange(location: range.location - before, length: range.length - inside)
        }

        private static func makeField(_ identifier: NSUserInterfaceItemIdentifier) -> NSTextField {
            let field = CSVCellField.wrap(NSTextField(labelWithString: ""))
            field.identifier = identifier
            field.cell?.truncatesLastVisibleLine = true
            field.maximumNumberOfLines = 1
            field.usesSingleLineMode = true
            return field
        }

        // MARK: Actions

        @objc func doubleClicked(_ sender: NSTableView) {
            let row = sender.clickedRow
            guard row >= 0, row < order.count, sender.clickedColumn >= 0 else { return }
            if let column = Int(sender.tableColumns[sender.clickedColumn].identifier.rawValue) {
                beginEditing(tableRow: row, column: column)
            } else {
                parent?.onOpenRow(order[row])
            }
        }

        // MARK: Editing

        /// Return / F2 on the selection: its first row, the first column.
        func editSelection() {
            guard let tableView, let row = tableView.selectedRowIndexes.first, let column = visibleColumns.first else { return }
            beginEditing(tableRow: row, column: column)
        }

        func beginEditing(tableRow row: Int, column: Int) {
            guard parent?.isEditable != false, let tableView, row < order.count, column < table.columnCount,
                  let columnIndex = tableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == "\(column)" }) else { return }
            if editing != nil { endEditing() }
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            tableView.scrollColumnToVisible(columnIndex)
            tableView.scrollRowToVisible(row)
            let field = CSVEditorField()
            field.cell = CSVEditorField.Cell(textCell: "")
            field.isEditable = true
            field.font = font
            field.textColor = SyntaxTheme.text
            field.backgroundColor = SyntaxTheme.background
            field.drawsBackground = true
            field.isBordered = false
            field.focusRingType = .none
            field.wantsLayer = true
            field.layer?.borderColor = NSColor.controlAccentColor.cgColor
            field.layer?.borderWidth = 1.5
            field.layer?.cornerRadius = 2
            field.usesSingleLineMode = false
            field.cell?.wraps = true
            field.cell?.isScrollable = false
            field.lineBreakMode = .byWordWrapping
            field.stringValue = table.value(row: order[row], column: column)
            field.delegate = self
            editing = (row, column, field)
            cancelEdit = false
            tableView.addSubview(field)
            layoutEditor()
            tableView.window?.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }

        /// Exactly over the cell; taller (downward) only when its text wraps
        /// or holds line breaks.
        private func layoutEditor() {
            guard let tableView, let editing,
                  let columnIndex = tableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == "\(editing.column)" }) else { return }
            let cell = tableView.frameOfCell(atColumn: columnIndex, row: editing.row)
            let text = editing.field.currentEditor()?.string ?? editing.field.stringValue
            let measured = (text.isEmpty ? " " : text).boundingRect(
                with: NSSize(width: max(1, cell.width - 2 * CSVEditorField.Cell.inset - 4), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
            let height = max(cell.height, ceil(measured.height) + 8)
            editing.field.frame = NSRect(x: cell.minX, y: cell.minY, width: cell.width, height: height)
            // The field editor keeps the rect it started with; follow the growth.
            if let editor = editing.field.currentEditor(), let clip = editor.superview, let fieldCell = editing.field.cell {
                let rect = fieldCell.drawingRect(forBounds: editing.field.bounds)
                clip.frame = rect
                editor.frame.size.width = rect.width
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            layoutEditor()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                if flags.contains(.shift) || flags.contains(.option) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    layoutEditor()
                } else {
                    endEditing()
                }
                return true
            case #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                textView.insertNewlineIgnoringFieldEditor(nil)
                layoutEditor()
                return true
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
                guard let editing else { return false }
                let columns = visibleColumns
                let step = selector == #selector(NSResponder.insertTab(_:)) ? 1 : -1
                let row = editing.row
                let next = columns.firstIndex(of: editing.column).map { $0 + step }
                endEditing()
                if let next, columns.indices.contains(next) { beginEditing(tableRow: row, column: columns[next]) }
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                cancelEdit = true
                endEditing()
                return true
            default:
                return false
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            finishEditing()
        }

        /// Saves (unless cancelled) and puts the focus back on the table.
        private func endEditing() {
            guard editing != nil else { return }
            finishEditing()
            if let tableView { tableView.window?.makeFirstResponder(tableView) }
        }

        private func finishEditing() {
            guard let (row, column, field) = editing else { return }
            editing = nil
            let value = field.stringValue
            field.delegate = nil
            field.removeFromSuperview()
            if !cancelEdit, row < order.count {
                let source = order[row]
                if value != table.value(row: source, column: column) {
                    // Shown at once; the reparse of the saved text follows.
                    beforeEdit = table
                    while table.rows[source].count <= column { table.rows[source].append("") }
                    table.rows[source][column] = value
                    tableView?.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integersIn: 0..<(tableView?.numberOfColumns ?? 0)))
                    parent?.onEditCell(source, column, value)
                }
            }
            cancelEdit = false
            if deferredUpdate, let parent {
                deferredUpdate = false
                DispatchQueue.main.async { [weak self] in self?.update(parent) }
            }
        }

        // MARK: Links

        /// ⌘-click: the cell's first web address, if it holds one.
        func openLink(at point: NSPoint) -> Bool {
            guard let tableView else { return false }
            let row = tableView.row(at: point), columnIndex = tableView.column(at: point)
            guard row >= 0, row < order.count, columnIndex >= 0,
                  let column = Int(tableView.tableColumns[columnIndex].identifier.rawValue),
                  let url = LinkDetector.firstLink(in: table.value(row: order[row], column: column)) else { return false }
            NSWorkspace.shared.open(url)
            return true
        }

        func makeMenu() -> NSMenu {
            let menu = NSMenu()
            menu.addItem(withTitle: "Edit Cell", action: #selector(editClickedCell), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Copy Rows", action: #selector(copyRows), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Copy Cell", action: #selector(copyCell), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Copy Column Values", action: #selector(copyColumn), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Show in Editor", action: #selector(showInEditor), keyEquivalent: "").target = self
            return menu
        }

        /// The right-clicked row joins the selection, as in Finder.
        private var targetRows: [Int] {
            guard let tableView else { return [] }
            var rows = tableView.selectedRowIndexes
            if tableView.clickedRow >= 0, !rows.contains(tableView.clickedRow) { rows = IndexSet(integer: tableView.clickedRow) }
            return rows.filter { $0 < order.count }.map { order[$0] }
        }

        /// Data columns in their on-screen order (they can be dragged).
        var visibleColumns: [Int] {
            tableView?.tableColumns.compactMap { Int($0.identifier.rawValue) } ?? []
        }

        @objc func copyRows() {
            let columns = visibleColumns
            let rows = targetRows.map { row in columns.map { table.value(row: row, column: $0) } }
            guard !rows.isEmpty else { return }
            Self.copy(CSVTable.serialize(rows, delimiter: "\t"))
        }

        @objc func copyCell() {
            guard let tableView, tableView.clickedRow >= 0, tableView.clickedRow < order.count, tableView.clickedColumn >= 0,
                  let column = Int(tableView.tableColumns[tableView.clickedColumn].identifier.rawValue) else { return }
            Self.copy(table.value(row: order[tableView.clickedRow], column: column))
        }

        @objc func copyColumn() {
            guard let tableView, tableView.clickedColumn >= 0,
                  let column = Int(tableView.tableColumns[tableView.clickedColumn].identifier.rawValue) else { return }
            Self.copy(order.map { table.value(row: $0, column: column) }.joined(separator: "\n"))
        }

        @objc func editClickedCell() {
            guard let tableView, tableView.clickedRow >= 0, tableView.clickedColumn >= 0,
                  let column = Int(tableView.tableColumns[tableView.clickedColumn].identifier.rawValue) else { return }
            beginEditing(tableRow: tableView.clickedRow, column: column)
        }

        @objc func showInEditor() {
            guard let row = targetRows.first else { return }
            parent?.onOpenRow(row)
        }

        private static func copy(_ text: String) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }

        // MARK: Find (`CSVTableFinder`)

        var firstVisibleRow: Int {
            guard let tableView else { return 0 }
            return max(0, tableView.rows(in: tableView.visibleRect).location)
        }

        /// Selects the row and scrolls the cell into view.
        func reveal(row: Int, column: Int) {
            guard let tableView, row < order.count else { return }
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            tableView.scrollRowToVisible(row)
            if let index = tableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == "\(column)" }) {
                tableView.scrollColumnToVisible(index)
            }
        }

        func reloadVisibleRows() {
            guard let tableView else { return }
            let rows = tableView.rows(in: tableView.visibleRect)
            guard rows.length > 0 else { return }
            tableView.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<NSMaxRange(rows)),
                                 columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
        }

        /// Replace / Replace All: shown at once, like an edited cell, while
        /// the text is spliced and reparsed.
        func applyFindEdits(_ edits: [(row: Int, column: Int, value: String)], actionName: String) {
            guard !edits.isEmpty, parent?.isEditable != false else { return }
            if editing != nil { endEditing() }
            beforeEdit = table
            for edit in edits where edit.row < table.rows.count {
                while table.rows[edit.row].count <= edit.column { table.rows[edit.row].append("") }
                table.rows[edit.row][edit.column] = edit.value
            }
            reloadVisibleRows()
            parent?.onEditCells(edits, actionName)
        }

        // MARK: Scroll sync

        /// The editor's top line: the row starting on or above it goes to
        /// the top (only while every row shows in file order).
        private func scroll(toLine line: Double) {
            guard let tableView, matches == nil, tableView.sortDescriptors.isEmpty, !table.rowLines.isEmpty,
                  let clip = tableView.enclosingScrollView?.contentView else { return }
            let target = Int(line)
            var low = 0, high = table.rowLines.count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if table.rowLines[mid] <= target { low = mid } else { high = mid - 1 }
            }
            let row = table.rowLines[low] <= target ? low : 0
            let y = target <= 1 ? 0 : tableView.rect(ofRow: row).minY
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y - clip.contentInsets.top))
            tableView.enclosingScrollView?.reflectScrolledClipView(clip)
        }
    }
}

/// ⌘C copies the selected rows, Return / F2 edits, ⌘-click opens a link;
/// ⌘F and Edit ▸ Find find in the table.
private final class CSVNSTableView: NSTableView, FindPaneView {
    weak var coordinator: CSVTableView.Coordinator?
    weak var findSession: FindSession?
    var findPane: FindSession.Pane { .rendered }

    override func performTextFinderAction(_ sender: Any?) {
        guard let findSession else { return super.performTextFinderAction(sender) }
        FindMenuAction.perform(sender, session: findSession, pane: findPane)
    }

    @objc func performFindPanelAction(_ sender: Any?) {
        findSession.map { FindMenuAction.perform(sender, session: $0, pane: findPane) }
    }

    @objc func copy(_ sender: Any?) {
        coordinator?.copyRows()
    }

    /// The open file's undo stack: ⌘Z here undoes cell edits and Format.
    weak var ownUndo: UndoManager?

    override var undoManager: UndoManager? { ownUndo ?? super.undoManager }

    @objc func undo(_ sender: Any?) { ownUndo?.undo() }
    @objc func redo(_ sender: Any?) { ownUndo?.redo() }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if ownUndo != nil, let valid = UndoRouting.validate(item, manager: ownUndo) { return valid }
        return super.validateUserInterfaceItem(item)
    }

    override func keyDown(with event: NSEvent) {
        let returnKey = event.keyCode == 36 || event.keyCode == 76
        if (returnKey || event.keyCode == 120), event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            coordinator?.editSelection()
            return
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.clickCount == 1,
           coordinator?.openLink(at: convert(event.locationInWindow, from: nil)) == true {
            return
        }
        super.mouseDown(with: event)
    }
}

/// The cell editor: Esc reaches the delegate even with nothing typed.
private final class CSVEditorField: NSTextField {
    /// The text inset like the cell's own label (`CSVCellField`), one line
    /// vertically centred, so editing doesn't shift it.
    final class Cell: NSTextFieldCell {
        static let inset: CGFloat = 4

        override func drawingRect(forBounds rect: NSRect) -> NSRect {
            let inset = rect.insetBy(dx: Self.inset, dy: 0)
            let height = min(inset.height, cellSize(forBounds: inset).height)
            return NSRect(x: inset.minX, y: inset.minY + max(0, (inset.height - height) / 2), width: inset.width, height: height)
        }

        override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
            super.edit(withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, event: event)
        }

        override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
            super.select(withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if let editor = currentEditor() as? NSTextView {
            _ = delegate.flatMap { ($0 as? NSControlTextEditingDelegate)?.control?(self, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))) }
        }
    }
}

/// Every other row a shade lighter; the selection in the editor's color.
private final class CSVRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("csv.row")
    var isOdd = false {
        didSet { if isOdd != oldValue { needsDisplay = true } }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        (isOdd ? NSColor.white.withAlphaComponent(0.025) : SyntaxTheme.background).setFill()
        dirtyRect.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        SyntaxTheme.selection.setFill()
        bounds.fill()
    }

    override var isEmphasized: Bool {
        get { false }
        set {}
    }
}

/// Labels padded inside their column, vertically centred.
private enum CSVCellField {
    static func wrap(_ field: NSTextField) -> NSTextField {
        field.cell = PaddedCell(textCell: "")
        field.lineBreakMode = .byTruncatingTail
        field.isBordered = false
        field.drawsBackground = false
        field.isEditable = false
        field.isSelectable = false
        return field
    }

    final class PaddedCell: NSTextFieldCell {
        override func drawingRect(forBounds rect: NSRect) -> NSRect {
            let inset = super.drawingRect(forBounds: rect.insetBy(dx: 6, dy: 0))
            let height = cellSize(forBounds: inset).height
            return NSRect(x: inset.minX, y: inset.minY + max(0, (inset.height - height) / 2), width: inset.width, height: height)
        }
    }
}
