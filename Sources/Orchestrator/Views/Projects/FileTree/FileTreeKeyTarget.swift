import AppKit
import SwiftUI

/// The file tree's keyboard: a zero-size AppKit view behind the rows that a
/// click on a row makes first responder (`FileTreeModel.focusKeys`). While it
/// has focus, the arrow keys walk the rows (`FileTreeModel.navigate`), ⌘⌫
/// moves the selected rows to the Trash and Edit ▸ Undo / Redo (⌘Z / ⇧⌘Z)
/// walk the tree's own stack (`FileTreeModel.undoManager`), so none of them
/// ever reaches a terminal or an editor, and a terminal's ⌘Z never brings
/// back a file.
struct FileTreeKeyTarget: NSViewRepresentable {
    let model: FileTreeModel
    /// ⌘⌫ (off in the Pull Requests workspace).
    var allowsDelete = true
    /// An arrow key, for the rows to act on.
    let onMove: (FileTreeKeyMove) -> Void

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.model = model
        view.allowsDelete = allowsDelete
        view.onMove = onMove
        model.keyTarget = view
    }

    final class KeyView: NSView, NSUserInterfaceValidations {
        weak var model: FileTreeModel?
        var allowsDelete = true
        var onMove: ((FileTreeKeyMove) -> Void)?

        override var acceptsFirstResponder: Bool { true }
        override var focusRingType: NSFocusRingType {
            get { .none }
            set {}
        }

        override var undoManager: UndoManager? { model?.undoManager ?? super.undoManager }

        override func keyDown(with event: NSEvent) {
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            // ⌫ (51) with ⌘, Finder's Move to Trash.
            if event.keyCode == 51, mods == .command, allowsDelete, let model {
                model.moveToTrash(model.selectedPaths)
                return
            }
            if mods.isEmpty, let move = FileTreeKeyMove(keyCode: event.keyCode), let onMove {
                onMove(move)
                return
            }
            super.keyDown(with: event)
        }

        @objc func undo(_ sender: Any?) { model?.undoManager.undo() }
        @objc func redo(_ sender: Any?) { model?.undoManager.redo() }

        func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
            UndoRouting.validate(item, manager: model?.undoManager) ?? false
        }
    }
}
