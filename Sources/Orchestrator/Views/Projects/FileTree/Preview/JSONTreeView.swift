import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorShared
import OrchestratorSyntax

/// A `JSONNode` tree in an `NSOutlineView`, One Dark colored: keys red,
/// strings green, numbers and booleans orange, null purple, and a closed
/// object or array summarized (`{…} 12 keys`). The root starts open.
/// What's expanded survives a reparse (typing beside it), matched by path.
/// ⌘C copies the selected value; the right-click menu copies a value, key
/// or `$.path`, expands or collapses a branch, and shows a node in the
/// editor (also a double-click). ⌘-click a string holding a web address
/// to open it. ⌘F finds in keys and values (`JSONTreeFinder`).
struct JSONTreeView: NSViewRepresentable {
    let root: JSONNode
    let fontSize: CGFloat
    var find: FindSession?
    let onOpenLine: (Int) -> Void
    /// The open file's undo stack (`EditorDocument.undoManager`).
    var undoManager: UndoManager?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = JSONOutlineView()
        outline.coordinator = context.coordinator
        outline.ownUndo = undoManager
        outline.style = .plain
        outline.headerView = nil
        outline.backgroundColor = SyntaxTheme.background
        outline.intercellSpacing = NSSize(width: 0, height: 0)
        outline.indentationPerLevel = 14
        outline.autoresizesOutlineColumn = false
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.allowsMultipleSelection = false
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("json"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.target = context.coordinator
        outline.doubleAction = #selector(Coordinator.doubleClicked(_:))
        outline.menu = context.coordinator.makeMenu()

        let scrollView = NSScrollView()
        scrollView.drawsBackground = true
        scrollView.backgroundColor = SyntaxTheme.background
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = outline
        context.coordinator.outline = outline
        context.coordinator.update(self)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        (scrollView.documentView as? JSONOutlineView)?.ownUndo = undoManager
        context.coordinator.update(self)
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        weak var outline: NSOutlineView?
        private var parent: JSONTreeView?
        private(set) var root: JSONNode?
        private(set) lazy var finder = JSONTreeFinder(coordinator: self)
        private var fontSize: CGFloat = 0
        private var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        /// Paths of the open branches, carried across reparses.
        private var expanded: Set<String> = ["$"]

        private static let cellID = NSUserInterfaceItemIdentifier("json.cell")
        /// Longer strings are cut in the row (the tooltip and Copy have them whole).
        private static let maxShown = 400

        func update(_ view: JSONTreeView) {
            parent = view
            if let find = view.find {
                finder.session = find
                find.register(finder, for: .rendered)
                (outline as? JSONOutlineView)?.findSession = find
            }
            let fontChanged = view.fontSize != fontSize
            if fontChanged {
                fontSize = view.fontSize
                font = NSFont.monospacedSystemFont(ofSize: view.fontSize, weight: .regular)
                outline?.rowHeight = ceil(view.fontSize * 1.6)
            }
            guard view.root !== root || fontChanged, let outline else { return }
            let isNew = view.root !== root
            if isNew, root != nil { expanded = currentlyExpanded() }
            let selectedPath = (outline.item(atRow: outline.selectedRow) as? JSONNode)?.path
            root = view.root
            outline.reloadData()
            if isNew { restore(view.root) }
            if let selectedPath, let row = row(forPath: selectedPath) {
                outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            if isNew { finder.contentDidChange() }
        }

        // MARK: Find (`JSONTreeFinder`)

        var selectedNode: JSONNode? {
            guard let outline, outline.selectedRow >= 0 else { return nil }
            return outline.item(atRow: outline.selectedRow) as? JSONNode
        }

        /// Opens the branches above `node`, selects its row and scrolls it
        /// to the middle when it's off screen.
        func reveal(_ node: JSONNode) {
            guard let outline else { return }
            var ancestors: [JSONNode] = []
            var parent = node.parent
            while let current = parent {
                ancestors.append(current)
                parent = current.parent
            }
            for ancestor in ancestors.reversed() where !outline.isItemExpanded(ancestor) { outline.expandItem(ancestor) }
            let row = outline.row(forItem: node)
            guard row >= 0 else { return }
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            let rect = outline.rect(ofRow: row)
            if let clip = outline.enclosingScrollView?.contentView, !clip.bounds.insetBy(dx: 0, dy: rect.height).contains(rect) {
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(0, rect.midY - clip.bounds.height / 2)))
                outline.enclosingScrollView?.reflectScrolledClipView(clip)
            }
            outline.scrollRowToVisible(row)
        }

        func reloadVisibleRows() {
            guard let outline else { return }
            let rows = outline.rows(in: outline.visibleRect)
            guard rows.length > 0 else { return }
            outline.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<NSMaxRange(rows)), columnIndexes: IndexSet(integer: 0))
        }

        private func currentlyExpanded() -> Set<String> {
            guard let outline else { return expanded }
            var paths: Set<String> = []
            for row in 0..<outline.numberOfRows {
                if let node = outline.item(atRow: row) as? JSONNode, outline.isItemExpanded(node) { paths.insert(node.path) }
            }
            return paths
        }

        private func restore(_ node: JSONNode) {
            guard node.isContainer, expanded.contains(node.path) else { return }
            outline?.expandItem(node)
            for child in node.children where child.isContainer { restore(child) }
        }

        private func row(forPath path: String) -> Int? {
            guard let outline else { return nil }
            return (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? JSONNode)?.path == path }
        }

        // MARK: Data

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let node = item as? JSONNode else { return root == nil ? 0 : 1 }
            return node.children.count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let node = item as? JSONNode else { return root! }
            return node.children[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            guard let node = item as? JSONNode else { return false }
            return node.isContainer && !node.children.isEmpty
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? JSONNode else { return nil }
            let field = (outlineView.makeView(withIdentifier: Self.cellID, owner: nil) as? NSTextField) ?? Self.makeField()
            field.attributedStringValue = label(for: node, expanded: outlineView.isItemExpanded(node))
            field.toolTip = node.kind == .string && (node.string?.count ?? 0) > 60 ? node.string : nil
            return field
        }

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            JSONRowView()
        }

        // An open branch drops its summary; a closed one shows it again.
        func outlineViewItemDidExpand(_ notification: Notification) { refresh(notification) }
        func outlineViewItemDidCollapse(_ notification: Notification) { refresh(notification) }

        private func refresh(_ notification: Notification) {
            guard let outline, let node = notification.userInfo?["NSObject"] as? JSONNode else { return }
            let row = outline.row(forItem: node)
            if row >= 0 { outline.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0)) }
        }

        private static func makeField() -> NSTextField {
            let field = NSTextField(labelWithString: "")
            field.identifier = cellID
            field.lineBreakMode = .byTruncatingTail
            field.maximumNumberOfLines = 1
            field.usesSingleLineMode = true
            return field
        }

        /// `key: value`, `3: value` in an array, `$` for the root.
        private func label(for node: JSONNode, expanded: Bool) -> NSAttributedString {
            let out = NSMutableAttributedString()
            func add(_ text: String, _ color: NSColor, found: JSONTreeFinder.Part? = nil) {
                let start = out.length
                out.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
                guard let found else { return }
                // Find matches, cut where the row cuts a long string.
                for (range, current) in finder.highlights(for: node, found) where NSMaxRange(range) <= (text as NSString).length {
                    let at = NSRange(location: start + range.location, length: range.length)
                    out.addAttribute(.backgroundColor, value: current ? FindColors.current : FindColors.match, range: at)
                    if current { out.addAttribute(.foregroundColor, value: FindColors.currentText, range: at) }
                }
            }
            if node.key != nil, let key = JSONTreeFinder.text(of: node, .key) {
                add(key, SyntaxTheme.red, found: .key)
                add(": ", SyntaxTheme.comment)
            } else if let index = node.index {
                add("\(index)", SyntaxTheme.comment)
                add(": ", SyntaxTheme.comment)
            } else if node.parent == nil {
                add("$ ", SyntaxTheme.comment)
            }
            let count = node.children.count
            switch node.kind {
            case .object:
                add(count == 0 ? "{}" : expanded ? "{" : "{…}", SyntaxTheme.text)
                if count > 0 { add("  \(count) \(count == 1 ? "key" : "keys")", SyntaxTheme.gutterText) }
            case .array:
                add(count == 0 ? "[]" : expanded ? "[" : "[…]", SyntaxTheme.text)
                if count > 0 { add("  \(count) \(count == 1 ? "item" : "items")", SyntaxTheme.gutterText) }
            case .string:
                let raw = node.raw
                add(raw.count > Self.maxShown ? String(raw.prefix(Self.maxShown)) + "…\"" : raw, SyntaxTheme.green, found: .value)
            case .number, .bool:
                add(node.raw, SyntaxTheme.orange, found: .value)
            case .null:
                add(node.raw, SyntaxTheme.purple, found: .value)
            }
            return out
        }

        // MARK: Actions

        @objc func doubleClicked(_ sender: NSOutlineView) {
            guard let node = sender.item(atRow: sender.clickedRow) as? JSONNode else { return }
            parent?.onOpenLine(node.line)
        }

        func makeMenu() -> NSMenu {
            let menu = NSMenu()
            menu.addItem(withTitle: "Copy Value", action: #selector(copyValue), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Copy Key", action: #selector(copyKey), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Copy Path", action: #selector(copyPath), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Expand All Below", action: #selector(expandAll), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Collapse All", action: #selector(collapseAll), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Show in Editor", action: #selector(showInEditor), keyEquivalent: "").target = self
            return menu
        }

        /// The right-clicked node, else the selected one.
        private var target: JSONNode? {
            guard let outline else { return nil }
            let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
            return outline.item(atRow: row) as? JSONNode
        }

        @objc func copyValue() {
            guard let node = target else { return }
            Self.copy(node.copyText)
        }

        @objc func copyKey() {
            guard let node = target else { return }
            Self.copy(node.key ?? node.index.map(String.init) ?? "$")
        }

        @objc func copyPath() {
            guard let node = target else { return }
            Self.copy(node.path)
        }

        @objc func expandAll() {
            guard let node = target ?? root else { return }
            outline?.expandItem(node, expandChildren: true)
        }

        @objc func collapseAll() {
            guard let root, let outline else { return }
            outline.collapseItem(root, collapseChildren: true)
            outline.expandItem(root)
        }

        @objc func showInEditor() {
            guard let node = target else { return }
            parent?.onOpenLine(node.line)
        }

        private static func copy(_ text: String) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}

/// ⌘C copies the selected value; ⌘-click a string holding a web address
/// opens it; ⌘F and Edit ▸ Find find in the tree.
private final class JSONOutlineView: NSOutlineView, FindPaneView {
    weak var coordinator: JSONTreeView.Coordinator?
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
        coordinator?.copyValue()
    }

    /// The open file's undo stack: ⌘Z here undoes Format.
    weak var ownUndo: UndoManager?

    override var undoManager: UndoManager? { ownUndo ?? super.undoManager }

    @objc func undo(_ sender: Any?) { ownUndo?.undo() }
    @objc func redo(_ sender: Any?) { ownUndo?.redo() }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if ownUndo != nil, let valid = UndoRouting.validate(item, manager: ownUndo) { return valid }
        return super.validateUserInterfaceItem(item)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.clickCount == 1 {
            let row = row(at: convert(event.locationInWindow, from: nil))
            if let node = item(atRow: row) as? JSONNode, let text = node.string, let url = LinkDetector.firstLink(in: text) {
                NSWorkspace.shared.open(url)
                return
            }
        }
        super.mouseDown(with: event)
    }
}

/// The selection in the editor's color.
private final class JSONRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        SyntaxTheme.selection.setFill()
        bounds.fill()
    }

    override var isEmphasized: Bool {
        get { false }
        set {}
    }
}
