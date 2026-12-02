import AppKit

/// Edit ▸ Undo / Redo (⌘Z / ⇧⌘Z) for an AppKit view whose changes live on
/// an undo stack of its own: the file viewer's tables (the open file's
/// stack, `EditorDocument.undoManager`) and the file tree (its trash
/// moves). The window's `undo:` only asks the window's stack, so such a
/// view answers `undo:` / `redo:` itself while it's first responder, and
/// validates the menu items from its stack.
enum UndoRouting {
    static let undo = NSSelectorFromString("undo:")
    static let redo = NSSelectorFromString("redo:")

    /// Enabled and titled from `manager` for Undo / Redo; nil for any other
    /// item (the view's own validation decides).
    @MainActor
    static func validate(_ item: NSValidatedUserInterfaceItem, manager: UndoManager?) -> Bool? {
        guard let action = item.action, action == undo || action == redo else { return nil }
        let isUndo = action == undo
        if let menuItem = item as? NSMenuItem {
            menuItem.title = isUndo
                ? (manager?.undoMenuItemTitle ?? "Undo")
                : (manager?.redoMenuItemTitle ?? "Redo")
        }
        return isUndo ? manager?.canUndo == true : manager?.canRedo == true
    }
}
