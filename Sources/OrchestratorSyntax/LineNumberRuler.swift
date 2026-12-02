import AppKit

/// Line numbers beside a TextKit 1 `NSTextView`, drawn only for the lines
/// on screen. Line starts are indexed once per edit (O(n) over UTF-16, a
/// couple of ms at the 2 MB cap); drawing binary-searches into them.
@MainActor
final class LineNumberRuler: NSRulerView {
    private weak var textView: NSTextView?
    private var lineStarts: [Int] = [0]
    var font: NSFont = .monospacedDigitSystemFont(ofSize: 11, weight: .regular) {
        didSet { updateThickness() }
    }

    init(textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        clientView = textView
        NotificationCenter.default.addObserver(
            self, selector: #selector(boundsChanged),
            name: NSView.boundsDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func boundsChanged(_ note: Notification) {
        guard let clip = note.object as? NSClipView, clip === scrollView?.contentView else { return }
        needsDisplay = true
    }

    func textDidChange() {
        let text = (textView?.string ?? "") as NSString
        var starts = [0]
        starts.reserveCapacity(text.length / 30 + 1)
        let length = text.length
        var buffer = [unichar](repeating: 0, count: 4096)
        var offset = 0
        while offset < length {
            let count = min(4096, length - offset)
            text.getCharacters(&buffer, range: NSRange(location: offset, length: count))
            for i in 0..<count where buffer[i] == 0x0A { starts.append(offset + i + 1) }
            offset += count
        }
        lineStarts = starts
        updateThickness()
        needsDisplay = true
    }

    private func updateThickness() {
        let digits = max(3, String(lineStarts.count).count)
        let width = ("8" as NSString).size(withAttributes: [.font: font]).width
        let thickness = ceil(CGFloat(digits) * width + 20)
        if ruleThickness != thickness { ruleThickness = thickness }
    }

    /// Index of the line holding `location`.
    func line(at location: Int) -> Int {
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= location { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// Where line `index` starts (UTF-16), clamped to the last line.
    func start(ofLine index: Int) -> Int {
        lineStarts[max(0, min(index, lineStarts.count - 1))]
    }

    var lineCount: Int { lineStarts.count }

    /// One label per visual row: a line's number on its first row and a dim
    /// ↪ on each row it wraps to, the caret's line brightened (and banded,
    /// as the text view bands it) across all of them.
    override func drawHashMarksAndLabels(in rect: NSRect) {
        SyntaxTheme.background.setFill()
        bounds.fill()
        guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer else { return }
        let glyphs = layoutManager.glyphRange(forBoundingRect: textView.visibleRect, in: container)
        let current = line(at: textView.selectedRange().location)
        let inset = textView.textContainerInset.height

        if let band = (textView as? CodeTextView)?.currentLineRect() {
            let y = convert(NSPoint(x: 0, y: band.minY), from: textView).y
            SyntaxTheme.currentLine.setFill()
            NSRect(x: 0, y: y, width: bounds.width, height: band.height).fill()
        }

        func draw(_ label: String, color: NSColor, fragment: NSRect) {
            let y = convert(NSPoint(x: 0, y: fragment.minY + inset), from: textView).y
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let text = label as NSString
            let size = text.size(withAttributes: attrs)
            text.draw(at: NSPoint(x: ruleThickness - size.width - 10, y: y + (fragment.height - size.height) / 2), withAttributes: attrs)
        }

        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { [self] fragment, _, _, glyphRange, _ in
            let character = layoutManager.characterIndexForGlyph(at: glyphRange.location)
            let index = line(at: character)
            if lineStarts[index] == character {
                draw("\(index + 1)", color: index == current ? SyntaxTheme.gutterCurrent : SyntaxTheme.gutterText, fragment: fragment)
            } else {
                draw("↪", color: index == current ? SyntaxTheme.gutterContinuationCurrent : SyntaxTheme.gutterContinuation, fragment: fragment)
            }
        }
        // The empty last line after a trailing newline.
        let extra = layoutManager.extraLineFragmentRect
        if !extra.isEmpty, extra.intersects(textView.visibleRect.offsetBy(dx: 0, dy: -inset)) {
            let index = lineStarts.count - 1
            draw("\(index + 1)", color: index == current ? SyntaxTheme.gutterCurrent : SyntaxTheme.gutterText, fragment: extra)
        }
    }
}
