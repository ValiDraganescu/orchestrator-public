import Foundation

/// An arrow key pressed while the file tree has the keyboard.
enum FileTreeKeyMove {
    case up, down, left, right

    init?(keyCode: UInt16) {
        switch keyCode {
        case 126: self = .up
        case 125: self = .down
        case 123: self = .left
        case 124: self = .right
        default: return nil
        }
    }
}

extension FileTreeModel {
    /// Selects one row, as a plain click does: the ⌘/⇧ selection is dropped,
    /// a file opens (through `onOpenFile` where the tree has one, else in the
    /// project viewer on its editor). A folder is only selected; opening and
    /// closing it is the caller's.
    func select(_ node: FileTreeNode, onOpenFile: ((String) -> Void)? = nil) {
        if !extraSelection.isEmpty { extraSelection = [] }
        if node.isDirectory {
            selectedPath = node.path
        } else if let onOpenFile {
            selectedPath = node.path
            onOpenFile(node.path)
        } else {
            // The tree opens the editor; the Changes list opens the diff.
            if diffPath != node.path { diffPath = nil }
            selectedPath = node.path
        }
    }

    /// An arrow key over `rows`, the tree's visible rows in order.
    ///   - up / down: the row above / below the selected one (the first or
    ///     last row when nothing visible is selected).
    ///   - right: a closed folder opens; an open one hands the selection to
    ///     its first row. Nothing on a file.
    ///   - left: an open folder closes; anything else hands the selection to
    ///     the folder it is in. Nothing at the top level.
    /// Returns the row to keep on screen: the one past the new selection in
    /// the direction of travel, so the next row is always in view.
    @discardableResult
    func navigate(_ move: FileTreeKeyMove, rows: [FileTreeNode], onOpenFile: ((String) -> Void)? = nil) -> String? {
        guard !rows.isEmpty else { return nil }
        guard let index = rows.firstIndex(where: { $0.path == selectedPath }) else {
            guard move == .up || move == .down else { return nil }
            let node = move == .down ? rows[0] : rows[rows.count - 1]
            select(node, onOpenFile: onOpenFile)
            return node.path
        }
        let node = rows[index]
        func go(to target: Int, lookahead: Int) -> String? {
            guard rows.indices.contains(target) else { return nil }
            if target != index { select(rows[target], onOpenFile: onOpenFile) }
            return rows[min(max(target + lookahead, 0), rows.count - 1)].path
        }
        switch move {
        case .up:
            return go(to: index - 1, lookahead: -1)
        case .down:
            return go(to: index + 1, lookahead: 1)
        case .right:
            guard node.isDirectory else { return nil }
            if !expanded.contains(node.path) {
                toggleExpanded(node.path)
                return node.path
            }
            // Its first row, when it has one showing.
            guard rows.indices.contains(index + 1),
                  (rows[index + 1].path as NSString).deletingLastPathComponent == node.path else { return nil }
            return go(to: index + 1, lookahead: 1)
        case .left:
            if node.isDirectory, expanded.contains(node.path) {
                toggleExpanded(node.path)
                return node.path
            }
            let parent = (node.path as NSString).deletingLastPathComponent
            guard let target = rows.firstIndex(where: { $0.path == parent }) else { return nil }
            return go(to: target, lookahead: -1)
        }
    }
}
