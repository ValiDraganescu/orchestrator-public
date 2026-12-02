import AppKit
import OrchestratorUI
import SwiftUI

/// Multi-line plain-text input for the "Up next" queue: Return is a newline,
/// ⌘↩ submits, ⇧⌘↩ submits to the front, Esc cancels. An `NSTextView` because
/// SwiftUI's `TextEditor` can't take ⌘↩ without a window-wide shortcut, and
/// hidden tabs stay mounted. TextKit 1 (see `ReadOnlyCodeView`).
struct PromptInputView: NSViewRepresentable {
    @Binding var text: String
    /// Bump to put the caret in this view.
    var focusToken: Int = 0
    var onSubmit: (_ front: Bool) -> Void
    var onCancel: (() -> Void)?
    @Environment(\.textScale) private var scale

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        let tv = PromptTextView(frame: .zero, textContainer: container)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.delegate = context.coordinator
        tv.onSubmit = { front in context.coordinator.parent.onSubmit(front) }
        tv.onCancel = { context.coordinator.parent.onCancel?() }
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        context.coordinator.textView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        let font = NSFont.systemFont(ofSize: 12 * scale)
        if tv.font != font { tv.font = font }
        tv.textColor = .labelColor
        tv.insertionPointColor = .labelColor
        if tv.string != text { tv.string = text }
        if focusToken != context.coordinator.focusToken {
            context.coordinator.focusToken = focusToken
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptInputView
        weak var textView: PromptTextView?
        var focusToken: Int

        init(_ parent: PromptInputView) {
            self.parent = parent
            // 0 = never asked; a view made after a bump (the panel just
            // opened, a row just went into editing) takes the caret.
            focusToken = 0
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            parent.text = tv.string
        }
    }
}

/// Takes ⌘↩ / ⇧⌘↩ / Esc before the menu or the text system does.
final class PromptTextView: NSTextView {
    var onSubmit: ((Bool) -> Void)?
    var onCancel: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, handle(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if handle(event) { return }
        super.keyDown(with: event)
    }

    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 36, 76: // Return, keypad Enter
            guard flags.contains(.command) else { return false }
            onSubmit?(flags.contains(.shift))
            return true
        case 53: // Esc
            guard let onCancel else { return false }
            onCancel()
            return true
        default:
            return false
        }
    }
}
