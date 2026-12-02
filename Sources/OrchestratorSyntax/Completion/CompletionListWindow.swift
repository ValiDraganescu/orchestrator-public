import AppKit

/// The completion list under the caret: a borderless child window of the
/// editor's that never becomes key, so the editor keeps the keyboard. One
/// row per suggestion: the kind's badge, the label with the typed letters
/// emphasised and its signature dimmed, and where it comes from on the
/// right; a footer line for the source's state ("TypeScript is starting…").
@MainActor
final class CompletionListWindow: NSPanel, NSTableViewDataSource, NSTableViewDelegate {
    struct Row {
        let item: CodeCompletion
        let matches: [Int]
    }

    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let footer = NSTextField(labelWithString: "")
    private var footerHeight: NSLayoutConstraint!
    private(set) var rows: [Row] = []
    private var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    var onAccept: ((Int) -> Void)?
    var onSelect: ((Int) -> Void)?

    static let visibleRows = 12

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        hasShadow = true
        backgroundColor = .clear
        isOpaque = false
        hidesOnDeactivate = false
        animationBehavior = .none

        let background = CompletionPanelBackground()
        contentView = background

        let column = NSTableColumn(identifier: .init("row"))
        table.addTableColumn(column)
        table.headerView = nil
        // No inset: the window's height is rows × row height.
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .regular
        table.focusRingType = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.doubleAction = #selector(doubleClicked)
        table.refusesFirstResponder = true

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false

        footer.textColor = .secondaryLabelColor
        footer.lineBreakMode = .byTruncatingTail
        footer.translatesAutoresizingMaskIntoConstraints = false

        background.addSubview(scroll)
        background.addSubview(footer)
        footerHeight = footer.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 3),
            scroll.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -3),
            scroll.topAnchor.constraint(equalTo: background.topAnchor, constant: 3),
            footer.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 9),
            footer.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -9),
            footer.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -3),
            footerHeight,
        ])
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var selectedIndex: Int { table.selectedRow }
    var rowHeight: CGFloat { table.rowHeight }

    /// Shows `rows`, sized to fit, with its top-left under the start of
    /// the word (`anchor`: the word's line in screen coordinates); above
    /// the line when the screen has no room below. `selected` is the row
    /// to select.
    func show(_ rows: [Row], selected: Int, status: String?, font: NSFont, anchor: NSRect, parent: NSWindow) {
        self.rows = rows
        self.font = font
        appearance = parent.effectiveAppearance
        let rowHeight = ceil(font.ascender - font.descender + font.leading) + 7
        table.rowHeight = rowHeight
        table.reloadData()

        footer.font = NSFont.systemFont(ofSize: max(font.pointSize - 2, 10))
        footer.stringValue = status ?? ""
        let footerSize = status == nil ? 0 : ceil(footer.font!.ascender - footer.font!.descender) + 8
        footerHeight.constant = footerSize

        let detailFont = NSFont.systemFont(ofSize: max(font.pointSize - 1, 10))
        var labelWidth: CGFloat = 120
        var rightWidth: CGFloat = 0
        for row in rows.prefix(300) {
            var width = (row.item.label as NSString).size(withAttributes: [.font: font]).width
            if let detail = row.item.labelDetail { width += (detail as NSString).size(withAttributes: [.font: font]).width }
            labelWidth = max(labelWidth, width)
            rightWidth = max(rightWidth, (Self.rightText(row.item) as NSString).size(withAttributes: [.font: detailFont]).width)
        }
        if let status { labelWidth = max(labelWidth, (status as NSString).size(withAttributes: [.font: footer.font!]).width - 30) }
        let badge = rowHeight - 6
        let width = min(max(badge + 14 + min(labelWidth, 340) + 18 + min(rightWidth, 200) + 14, 260), 600)
        let visible = CGFloat(min(max(rows.count, rows.isEmpty ? 0 : 1), Self.visibleRows))
        let height = visible * rowHeight + 6 + footerSize

        let screen = parent.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        var origin = NSPoint(x: anchor.minX - badge - 12, y: anchor.minY - height - 3)
        if origin.y < screen.minY { origin.y = anchor.maxY + 3 }
        origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - width - 4)
        setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
        table.tableColumns.first?.width = width - 6
        if parent.childWindows?.contains(self) != true { parent.addChildWindow(self, ordered: .above) }
        select(selected)
        orderFront(nil)
    }

    func dismiss() {
        parent?.removeChildWindow(self)
        orderOut(nil)
        rows = []
    }

    func select(_ row: Int) {
        guard !rows.isEmpty else { return }
        let row = min(max(row, 0), rows.count - 1)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        onSelect?(row)
    }

    /// Arrows wrap at either end; page keys stop there.
    func move(by delta: Int) {
        guard !rows.isEmpty else { return }
        let current = max(selectedIndex, 0)
        if abs(delta) == 1 {
            select((current + delta + rows.count) % rows.count)
        } else {
            select(current + delta)
        }
    }

    /// The selected row's frame on screen (the details pane sits beside it).
    var listFrame: NSRect { frame }

    @objc private func clicked() {
        if table.clickedRow >= 0 { select(table.clickedRow) }
    }

    @objc private func doubleClicked() {
        if table.clickedRow >= 0 { onAccept?(table.clickedRow) }
    }

    /// What the row shows on the right: the label's description (a
    /// module), else the type, else where the word came from.
    static func rightText(_ item: CodeCompletion) -> String {
        if let description = item.labelDescription, !description.isEmpty { return description }
        if let detail = item.detail, !detail.isEmpty, !detail.contains("\n"), detail.count <= 60 { return detail }
        switch item.source {
        case .server: return ""
        case .index: return "project"
        case .words: return "word"
        case .keyword: return "keyword"
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { CompletionRowBackground() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = rows[row]
        let item = entry.item
        let cell = (tableView.makeView(withIdentifier: CompletionRowView.identifier, owner: nil) as? CompletionRowView) ?? CompletionRowView()
        let label = NSMutableAttributedString(string: item.label, attributes: [
            .font: font,
            .foregroundColor: SyntaxTheme.text,
            .strikethroughStyle: item.deprecated ? NSUnderlineStyle.single.rawValue : 0,
        ])
        let bold = NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .bold)
        let labelLength = (item.label as NSString).length
        for offset in entry.matches where offset < labelLength {
            label.addAttributes([.font: bold, .foregroundColor: SyntaxTheme.cursor], range: NSRange(location: offset, length: 1))
        }
        if let detail = item.labelDetail, !detail.isEmpty {
            label.append(NSAttributedString(string: detail, attributes: [.font: font, .foregroundColor: SyntaxTheme.comment]))
        }
        cell.configure(badge: CompletionKindBadge.image(item.kind, size: tableView.rowHeight - 8),
                       label: label, right: Self.rightText(item),
                       rightFont: NSFont.systemFont(ofSize: max(font.pointSize - 1, 10)))
        return cell
    }
}

/// One row: badge, label, right-hand text.
private final class CompletionRowView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("completion-row")
    private let badge = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let right = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        for view in [badge, label, right] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        label.lineBreakMode = .byTruncatingTail
        right.lineBreakMode = .byTruncatingHead
        right.alignment = .right
        right.textColor = SyntaxTheme.comment
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        right.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.widthAnchor.constraint(equalTo: badge.heightAnchor),
            badge.heightAnchor.constraint(equalTo: heightAnchor, constant: -8),
            label.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 7),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            right.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 16),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),
            right.widthAnchor.constraint(lessThanOrEqualToConstant: 240),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(badge image: NSImage, label text: NSAttributedString, right detail: String, rightFont: NSFont) {
        badge.image = image
        label.attributedStringValue = text
        right.font = rightFont
        right.stringValue = detail
    }
}

/// The selected row: the editor's selection color, rounded.
private final class CompletionRowBackground: NSTableRowView {
    override var isEmphasized: Bool { get { true } set {} }
    override func drawSelection(in dirtyRect: NSRect) {
        SyntaxTheme.selection.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 0), xRadius: 5, yRadius: 5).fill()
    }
}

/// The list's and the details pane's ground: the editor's background,
/// rounded, with a hairline edge.
final class CompletionPanelBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        SyntaxTheme.background.setFill()
        path.fill()
        SyntaxTheme.gutterContinuation.setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}
