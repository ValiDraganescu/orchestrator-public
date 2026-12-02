import AppKit

/// Rainbow brackets and the caret's matching pair in the editor.
///
/// Colors are added at draw time through the layout manager's delegate, on
/// top of whatever Neon set as temporary attributes, so the two never fight
/// over a range and a bracket's color is always its current depth: inserting
/// a `{` recolors every bracket after it on the next draw, though Neon only
/// restyles the edited span. The index (`BracketPairs`) is rebuilt lazily,
/// on the first draw after an edit.
@MainActor
final class BracketHighlighter: NSObject, NSLayoutManagerDelegate {
    weak var textView: NSTextView?
    private var observer: NSObjectProtocol?
    private var pairs = BracketPairs()
    private var stale = true

    /// nil = no bracket colors (Markdown, plain text).
    var syntax: BracketSyntax? {
        didSet {
            guard syntax != oldValue else { return }
            stale = true
            textView?.needsDisplay = true
        }
    }

    init(textView: NSTextView) {
        self.textView = textView
        super.init()
        textView.layoutManager?.delegate = self
        // Every edit path (typing, reload, `string =`) ends here.
        observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: textView.textStorage, queue: nil
        ) { [weak self] note in
            guard let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.stale = true
                // Depths after the edit changed too; Neon redraws only its span.
                if let textView = self.textView { textView.setNeedsDisplay(textView.visibleRect) }
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// The current index; nil without a syntax.
    func current() -> BracketPairs? {
        guard let syntax, let textView else { return nil }
        if stale {
            pairs = BracketPairs.scan(textView.string as NSString, syntax: syntax)
            stale = false
        }
        return pairs
    }

    /// The offsets of the bracket pair the caret touches, if any.
    func matchedPair() -> (Int, Int)? {
        guard let textView else { return nil }
        let selection = textView.selectedRange()
        guard selection.length == 0 else { return nil }
        return current()?.pair(atCaret: selection.location)
    }

    // MARK: NSLayoutManagerDelegate

    nonisolated func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldUseTemporaryAttributes attrs: [NSAttributedString.Key: Any] = [:],
        forDrawingToScreen toScreen: Bool,
        atCharacterIndex charIndex: Int,
        effectiveRange effectiveCharRange: NSRangePointer?
    ) -> [NSAttributedString.Key: Any]? {
        MainActor.assumeIsolated {
            guard toScreen, let pairs = current() else { return attrs }
            if let entry = pairs.entry(at: charIndex) {
                effectiveCharRange?.pointee = NSRange(location: charIndex, length: 1)
                var colored = attrs
                colored[.foregroundColor] = Self.color(depth: pairs.depth(entry))
                return colored
            }
            // Stop this run before the next bracket so it gets its own.
            if let range = effectiveCharRange?.pointee, NSMaxRange(range) > charIndex,
               let next = pairs.next(from: charIndex + 1), next < NSMaxRange(range) {
                effectiveCharRange?.pointee = NSRange(location: charIndex, length: next - charIndex)
            }
            return attrs
        }
    }

    // MARK: Colors

    /// VS Code's bracket pair colors, cycling by depth; red for a bracket
    /// with no partner.
    static let rainbow: [NSColor] = [
        SyntaxTheme.pair(0xffd700, 0x0431fa),
        SyntaxTheme.pair(0xda70d6, 0x319331),
        SyntaxTheme.pair(0x179fff, 0x7b3814),
    ]
    static let unmatched = SyntaxTheme.pair(0xff1212, 0xe51400)
    /// Behind the caret's pair.
    static let matchFill = SyntaxTheme.pair(0x3b514d, 0xc6e3d6)
    static let matchOutline = SyntaxTheme.pair(0x6a8a84, 0x8fbfa9)

    static func color(depth: Int) -> NSColor {
        depth < 0 ? unmatched : rainbow[depth % rainbow.count]
    }
}
