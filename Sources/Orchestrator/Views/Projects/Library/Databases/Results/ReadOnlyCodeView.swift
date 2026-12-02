import SwiftUI
import AppKit
import OrchestratorSyntax
import OrchestratorUI

/// Selectable, non-editable code (an approval's SQL, a finding's check, the
/// JSON of a result) in an `NSTextView`, so large text stays fast.
/// Highlighting runs off the main actor (`SyntaxHighlighter`) and is
/// applied when it's ready, only to the text it was computed for.
struct ReadOnlyCodeView: NSViewRepresentable {
    let text: String
    var language: SyntaxLanguage? = .sql
    var fontSize: CGFloat = 12
    var wraps = true
    @Environment(\.textScale) private var scale

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// TextKit 1, laid out up front. `NSTextView.scrollableTextView()` is
    /// TextKit 2, whose viewport layout on every scroll frame marks layout
    /// needed up the view tree: the enclosing `NSHostingView` then
    /// re-measured the whole Databases page per frame (~150 ms each,
    /// scrolling at ~6 fps).
    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = false
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        let tv = NSTextView(frame: .zero, textContainer: container)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let scroll = NSScrollView()
        scroll.documentView = tv
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = false
        tv.drawsBackground = true
        tv.backgroundColor = SyntaxTheme.background
        tv.textContainerInset = NSSize(width: 8, height: 8)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        if !wraps {
            scroll.hasHorizontalScroller = true
            tv.isHorizontallyResizable = true
            tv.autoresizingMask = []
            tv.textContainer?.widthTracksTextView = false
            tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        context.coordinator.textView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.show(text, language: language, size: fontSize * scale)
    }

    @MainActor
    final class Coordinator {
        weak var textView: NSTextView?
        private var shown: String?
        private var size: CGFloat = 0
        private var generation = 0

        func show(_ text: String, language: SyntaxLanguage?, size: CGFloat) {
            guard let tv = textView, text != shown || size != self.size else { return }
            shown = text
            self.size = size
            generation += 1
            let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            // Small text is laid out whole (a stable frame while scrolling);
            // a big JSON result only where it's seen.
            tv.layoutManager?.allowsNonContiguousLayout = text.utf16.count > 200_000
            tv.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: SyntaxTheme.text,
            ]))
            guard let language, text.utf16.count < 400_000 else { return }
            let mine = generation
            Task.detached(priority: .userInitiated) {
                let runs = SyntaxHighlighter.runs(in: text, language: language)
                await MainActor.run { [weak self] in
                    guard let self, self.generation == mine, let storage = self.textView?.textStorage,
                          storage.length == (text as NSString).length else { return }
                    storage.beginEditing()
                    for run in runs {
                        guard let color = SyntaxTheme.color(for: run.name), NSMaxRange(run.range) <= storage.length else { continue }
                        storage.addAttribute(.foregroundColor, value: color, range: run.range)
                    }
                    storage.endEditing()
                }
            }
        }
    }
}
