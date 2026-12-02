import Foundation

/// Replace the editor's whole text as one undoable edit (Format JSON): the
/// editor applies each new `id` once, changing only the span that differs,
/// with `actionName` on Edit → Undo.
public struct EditorEdit: Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let actionName: String

    public init(text: String, actionName: String) {
        self.id = UUID()
        self.text = text
        self.actionName = actionName
    }
}
