import SwiftUI
import AppKit
import OrchestratorDatabases
import OrchestratorSyntax
import OrchestratorUI

/// A statement's rows in an `NSTableView` (view-based, cells reused), so
/// 5000 rows scroll smoothly. Rebuilt only when `identity` (a run, a page)
/// or the text scale changes, never per keystroke elsewhere on the page.
/// NULL in italic grey, numbers right-aligned, the column's type under
/// its name, a header click sorts locally, a click selects a cell, ⌘C copies
/// it (several rows: TSV), and the right-click menu copies rows as TSV /
/// JSON / INSERT.
struct ResultGrid: NSViewRepresentable {
    let result: StatementResult
    let identity: String
    /// The INSERT target when rows are copied as INSERT.
    var tableName: String?
    /// The selected row (index into `result.rows`), for a record panel.
    var onSelectRow: ((Int?) -> Void)?
    @Environment(\.textScale) private var scale

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = ResultTableView()
        table.style = .plain
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = SyntaxTheme.background
        table.gridStyleMask = [.solidHorizontalGridLineMask]
        table.gridColor = NSColor.white.withAlphaComponent(0.06)
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.headerView = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: 100, height: 34))
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.action = #selector(Coordinator.clicked(_:))
        table.onCopy = { [weak coordinator = context.coordinator] in coordinator?.copySelection() }
        let menu = NSMenu()
        menu.delegate = context.coordinator
        table.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = SyntaxTheme.background
        context.coordinator.table = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.onSelectRow = onSelectRow
        c.tableName = tableName
        guard c.identity != identity || c.scale != scale else { return }
        c.load(result, identity: identity, scale: scale)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        weak var table: ResultTableView?
        var identity: String?
        var scale: CGFloat = 1
        var result = StatementResult()
        var tableName: String?
        var onSelectRow: ((Int?) -> Void)?
        /// Display order: indices into `result.rows`.
        private var order: [Int] = []
        private var numeric: [Bool] = []
        private var selectedCell: (row: Int, column: Int)?
        private var sort: (column: Int, ascending: Bool)?

        private var font: NSFont { .monospacedSystemFont(ofSize: 11.5 * scale, weight: .regular) }
        private var nullFont: NSFont {
            let base = NSFont.monospacedSystemFont(ofSize: 11.5 * scale, weight: .regular)
            return NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        }

        func load(_ result: StatementResult, identity: String, scale: CGFloat) {
            guard let table else { return }
            self.result = result
            self.identity = identity
            self.scale = scale
            order = Array(result.rows.indices)
            numeric = result.columns.map(\.isNumeric)
            selectedCell = nil
            sort = nil
            for col in table.tableColumns.reversed() { table.removeTableColumn(col) }
            // The row count is still the previous result's: addTableColumn
            // makes cells for every row it knows, so take the new count first.
            table.reloadData()
            table.rowHeight = ceil(20 * scale)
            table.headerView?.frame.size.height = ceil(34 * scale)

            let index = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("#"))
            index.headerCell = GridHeaderCell(name: "#", type: nil, scale: scale)
            index.width = max(36, CGFloat(String(result.rows.count).count) * 8 * scale + 16)
            table.addTableColumn(index)

            let charWidth = 7.2 * scale
            for (i, col) in result.columns.enumerated() {
                let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c\(i)"))
                column.headerCell = GridHeaderCell(name: col.name, type: col.typeLabel, scale: scale)
                column.sortDescriptorPrototype = NSSortDescriptor(key: "c\(i)", ascending: true)
                var longest = max(col.name.count + 2, col.typeLabel.count)
                for row in result.rows.prefix(100) where i < row.count {
                    longest = max(longest, min(row[i]?.count ?? 4, 48))
                }
                column.width = min(max(CGFloat(longest) * charWidth + 20, 60), 380)
                column.minWidth = 40
                table.addTableColumn(column)
            }
            table.reloadData()
            table.scrollRowToVisible(0)
            // Called from updateNSView: publish after this view update.
            let report = onSelectRow
            DispatchQueue.main.async { report?(nil) }
        }

        // MARK: Data

        func numberOfRows(in tableView: NSTableView) -> Int { order.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, row < order.count else { return nil }
            let id = tableColumn.identifier
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? GridCell) ?? GridCell(identifier: id)
            let field = cell.field
            if id.rawValue == "#" {
                field.stringValue = "\(row + 1)"
                field.textColor = NSColor(white: 0.42, alpha: 1)
                field.font = font
                field.alignment = .right
                cell.isSelectedCell = false
                return cell
            }
            let c = Int(id.rawValue.dropFirst()) ?? 0
            let values = result.rows[order[row]]
            let value = c < values.count ? values[c] : nil
            if let value {
                field.stringValue = Self.display(value)
                field.font = font
                field.textColor = SyntaxTheme.text
            } else {
                field.stringValue = "NULL"
                field.font = nullFont
                field.textColor = NSColor(white: 0.5, alpha: 1)
            }
            field.alignment = c < numeric.count && numeric[c] ? .right : .left
            cell.isSelectedCell = selectedCell.map { $0.row == row && $0.column == c } ?? false
            return cell
        }

        /// One line, capped, so a 1 MB jsonb never lays out in a cell.
        static func display(_ value: String) -> String {
            let capped = value.count > 400 ? String(value.prefix(400)) + "…" : value
            return capped.replacingOccurrences(of: "\n", with: "⏎ ").replacingOccurrences(of: "\t", with: " ")
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let d = tableView.sortDescriptors.first, let key = d.key, let c = Int(key.dropFirst()) else { return }
            sort = (c, d.ascending)
            order = ResultSort.order(result.rows, column: c, ascending: d.ascending, numeric: c < numeric.count && numeric[c])
            for col in tableView.tableColumns {
                guard let header = col.headerCell as? GridHeaderCell, let i = Int(col.identifier.rawValue.dropFirst()) else { continue }
                header.sortMark = i == c ? (d.ascending ? " ↑" : " ↓") : ""
            }
            tableView.headerView?.needsDisplay = true
            selectedCell = nil
            tableView.reloadData()
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table else { return }
            let rows = table.selectedRowIndexes
            onSelectRow?(rows.count == 1 ? order[rows.first!] : nil)
        }

        @objc func clicked(_ sender: NSTableView) {
            let row = sender.clickedRow
            let column = sender.clickedColumn
            let previous = selectedCell
            if row >= 0, column >= 0, let c = Int(sender.tableColumns[column].identifier.rawValue.dropFirst()) {
                selectedCell = (row, c)
            } else {
                selectedCell = nil
            }
            var rows = IndexSet()
            if let previous { rows.insert(previous.row) }
            if let s = selectedCell { rows.insert(s.row) }
            let valid = rows.filteredIndexSet { $0 < order.count }
            sender.reloadData(forRowIndexes: valid, columnIndexes: IndexSet(sender.tableColumns.indices))
        }

        // MARK: Copy

        private var selectedRowIndices: [Int] {
            guard let table else { return [] }
            return table.selectedRowIndexes.filter { $0 < order.count }.map { order[$0] }
        }

        func copySelection() {
            guard let table else { return }
            let rows = table.selectedRowIndexes
            if rows.count <= 1, let cell = selectedCell, cell.row < order.count {
                let values = result.rows[order[cell.row]]
                DatabasesStyle.copy(cell.column < values.count ? values[cell.column] ?? "NULL" : "")
                return
            }
            copyRows(.tsv)
        }

        func copyRows(_ format: ResultFormat) {
            let picked = selectedRowIndices
            let rows = (picked.isEmpty ? (table?.clickedRow).flatMap { $0 >= 0 && $0 < order.count ? [order[$0]] : nil } ?? [] : picked)
                .map { result.rows[$0] }
            guard !rows.isEmpty else { return }
            DatabasesStyle.copy(format.render(columns: result.columns, rows: rows, table: tableName))
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let table else { return }
            let clicked = table.clickedRow
            if clicked >= 0, !table.selectedRowIndexes.contains(clicked) {
                table.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
            }
            if table.clickedColumn > 0 {
                let item = NSMenuItem(title: "Copy Value", action: #selector(copyValue), keyEquivalent: "")
                item.target = self
                item.tag = table.clickedColumn
                menu.addItem(item)
                let name = NSMenuItem(title: "Copy Column Name", action: #selector(copyColumnName), keyEquivalent: "")
                name.target = self
                name.tag = table.clickedColumn
                menu.addItem(name)
                menu.addItem(.separator())
            }
            for format in [ResultFormat.tsv, .json, .insert] {
                let item = NSMenuItem(title: "Copy Rows as \(format.title)", action: #selector(copyAs(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = format.rawValue
                menu.addItem(item)
            }
        }

        @objc private func copyValue(_ sender: NSMenuItem) {
            guard let table, table.clickedRow >= 0, table.clickedRow < order.count,
                  let c = Int(table.tableColumns[sender.tag].identifier.rawValue.dropFirst()) else { return }
            let values = result.rows[order[table.clickedRow]]
            DatabasesStyle.copy(c < values.count ? values[c] ?? "NULL" : "")
        }

        @objc private func copyColumnName(_ sender: NSMenuItem) {
            guard let table, let c = Int(table.tableColumns[sender.tag].identifier.rawValue.dropFirst()), c < result.columns.count else { return }
            DatabasesStyle.copy(result.columns[c].name)
        }

        @objc private func copyAs(_ sender: NSMenuItem) {
            guard let raw = sender.representedObject as? String, let format = ResultFormat(rawValue: raw) else { return }
            copyRows(format)
        }
    }
}

/// The table, with ⌘C (Edit ▸ Copy) routed to the grid's copy.
final class ResultTableView: NSTableView {
    var onCopy: (() -> Void)?

    @objc func copy(_ sender: Any?) { onCopy?() }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return numberOfRows > 0 }
        return super.validateUserInterfaceItem(item)
    }
}

/// A reused cell: one text field; the selected cell gets a tinted box.
final class GridCell: NSTableCellView {
    let field = NSTextField(labelWithString: "")
    var isSelectedCell = false {
        didSet {
            layer?.backgroundColor = isSelectedCell ? NSColor.controlAccentColor.withAlphaComponent(0.28).cgColor : nil
        }
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.truncatesLastVisibleLine = true
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// The column's name on top, its type under it (and the sort arrow). It
/// paints its whole cell itself: the system header hands `drawInterior`
/// only a 14pt title strip and paints only that band, so two lines drawn
/// through `super` came out clipped and half invisible.
final class GridHeaderCell: NSTableHeaderCell {
    let name: String
    let typeName: String?
    let scale: CGFloat
    var sortMark = ""

    init(name: String, type: String?, scale: CGFloat) {
        self.name = name
        self.typeName = type
        self.scale = scale
        super.init(textCell: "")
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// `NSCell.copy` is `NSCopyObject`: it bit-copies the Swift stored
    /// properties without retaining them, so the copy AppKit makes while
    /// drawing or tracking the header released `name` / `typeName` a second
    /// time on dealloc (SIGSEGV in `__ivar_destroyer`, 2026-11-10). Build a
    /// real instance instead.
    override func copy(with zone: NSZone? = nil) -> Any {
        let copy = GridHeaderCell(name: name, type: typeName, scale: scale)
        copy.sortMark = sortMark
        copy.state = state
        copy.isHighlighted = isHighlighted
        copy.controlView = controlView
        return copy
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        SyntaxTheme.background.blended(withFraction: 0.12, of: .white)?.setFill()
        cellFrame.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: cellFrame.maxX - 1, y: cellFrame.minY + 6, width: 1, height: max(0, cellFrame.height - 12)).fill()
        NSRect(x: cellFrame.minX, y: cellFrame.maxY - 1, width: cellFrame.width, height: 1).fill()
        drawLabels(in: cellFrame)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {}

    private func drawLabels(in cellFrame: NSRect) {
        let inset = cellFrame.insetBy(dx: 8, dy: 3)
        let title = NSAttributedString(string: name + sortMark, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5 * scale, weight: .semibold),
            .foregroundColor: NSColor(white: 0.9, alpha: 1),
        ])
        if let type = typeName {
            title.draw(with: NSRect(x: inset.minX, y: inset.minY, width: inset.width, height: inset.height / 2 + 2),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            NSAttributedString(string: type, attributes: [
                .font: NSFont.systemFont(ofSize: 9.5 * scale),
                .foregroundColor: NSColor(white: 0.6, alpha: 1),
            ]).draw(with: NSRect(x: inset.minX, y: inset.midY + 1, width: inset.width, height: inset.height / 2),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        } else {
            title.draw(with: NSRect(x: inset.minX, y: inset.midY - 7 * scale, width: inset.width, height: inset.height),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
}
