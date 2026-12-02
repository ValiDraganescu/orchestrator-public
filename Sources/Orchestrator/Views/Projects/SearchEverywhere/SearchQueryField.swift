import AppKit
import SwiftUI
import OrchestratorUI

/// The popup's query field, in AppKit so it takes the keyboard itself.
/// SwiftUI's `@FocusState` can't pull focus out of an AppKit view (the
/// file viewer's editor), and the old `selectAll` sent down the responder
/// chain then selected the open file, so the first keystroke replaced it.
/// This field becomes first responder when it lands in a window and
/// whenever `selectTick` changes, and selects only its own text.
struct SearchQueryField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let fontSize: CGFloat
    /// Bumped to take focus again and select the query (reopening).
    let selectTick: Int
    @Environment(\.textScale) private var textScale

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byClipping
        field.delegate = context.coordinator
        field.stringValue = text
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        apply(field)
        field.selectTick = selectTick
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text, field.currentEditor() == nil || !context.coordinator.editing {
            field.stringValue = text
        }
        apply(field)
        if field.selectTick != selectTick {
            field.selectTick = selectTick
            field.focusAndSelect()
        }
    }

    private func apply(_ field: Field) {
        let size = fontSize * textScale
        if field.font?.pointSize != size {
            field.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        }
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .font: NSFont.systemFont(ofSize: size),
            .foregroundColor: NSColor.placeholderTextColor,
        ])
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var editing = false
        init(text: Binding<String>) { self.text = text }

        func controlTextDidBeginEditing(_ obj: Notification) { editing = true }
        func controlTextDidEndEditing(_ obj: Notification) { editing = false }
        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            editing = true
            if text.wrappedValue != field.stringValue { text.wrappedValue = field.stringValue }
        }
    }

    final class Field: NSTextField {
        var selectTick = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            // After the hosting pass, so nothing in this one takes it back.
            DispatchQueue.main.async { [weak self] in self?.focusAndSelect() }
        }

        /// Take the keyboard and select the whole query, so typing replaces it.
        func focusAndSelect() {
            guard let window else { return }
            if currentEditor() == nil || window.firstResponder !== currentEditor() {
                window.makeFirstResponder(self)
            }
            currentEditor()?.selectAll(nil)
        }

        /// True while this field (its field editor) has the keyboard.
        var hasFocus: Bool {
            guard let editor = currentEditor() else { return false }
            return window?.firstResponder === editor
        }
    }
}
