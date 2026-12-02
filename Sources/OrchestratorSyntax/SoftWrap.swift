import AppKit

/// Soft wrap's hanging indent: a wrapped line's continuation rows start at
/// the line's own indentation (and, in Markdown, after its list or quote
/// marker), so a wrapped row never reads as a new line at column 0.
///
/// It's a paragraph style per line (`headIndent`), kept in the text storage.
/// Neon colors through temporary attributes and ignores attribute-only
/// edits, so restyling never disturbs highlighting. Tabs use one interval
/// (`tabWidth` spaces) whether wrapping or not, so turning wrap on doesn't
/// move text sideways.
enum SoftWrap {
    static let tabWidth = 4
    /// Deeper indentation hangs no further, so a nested line keeps room.
    static let maxColumns = 40

    /// Columns a continuation row of the line in `lineRange` starts at:
    /// its leading spaces and tabs (a tab to the next multiple of
    /// `tabWidth`), plus in Markdown a list marker (`- `, `* `, `+ `, `12. `,
    /// `3) `, with a `[ ] ` task box) or quote markers (`> > `).
    static func hangingColumns(in text: NSString, lineRange: NSRange, markdown: Bool) -> Int {
        var columns = 0
        var i = lineRange.location
        let end = NSMaxRange(lineRange)
        while i < end {
            let c = text.character(at: i)
            if c == 0x20 { columns += 1 } else if c == 0x09 { columns += tabWidth - columns % tabWidth } else { break }
            i += 1
        }
        if markdown, i < end {
            columns += markerLength(in: text, from: i, end: end)
        }
        return min(columns, maxColumns)
    }

    /// The Markdown marker at `start` and the spaces after it, in columns.
    private static func markerLength(in text: NSString, from start: Int, end: Int) -> Int {
        func isSpace(_ i: Int) -> Bool { i < end && text.character(at: i) == 0x20 }
        func spaces(from i: Int) -> Int {
            var j = i
            while isSpace(j) { j += 1 }
            return j - i
        }
        var i = start
        let c = text.character(at: i)
        if c == 0x3E { // >
            while i < end, text.character(at: i) == 0x3E {
                i += 1
                if isSpace(i) { i += 1 }
            }
            return i - start
        }
        if c == 0x2D || c == 0x2A || c == 0x2B, isSpace(i + 1) { // - * +
            i += 1
            i += spaces(from: i)
            if i + 3 < end, text.character(at: i) == 0x5B, text.character(at: i + 2) == 0x5D, isSpace(i + 3) {
                let mark = text.character(at: i + 1)
                if mark == 0x20 || mark == 0x78 || mark == 0x58 { // [ ] [x] [X]
                    i += 3
                    i += spaces(from: i)
                }
            }
            return i - start
        }
        var digits = 0
        while i < end, digits < 9, (0x30...0x39).contains(text.character(at: i)) {
            i += 1
            digits += 1
        }
        if digits > 0, i < end, text.character(at: i) == 0x2E || text.character(at: i) == 0x29, isSpace(i + 1) { // . )
            i += 1
            i += spaces(from: i)
            return i - start
        }
        return 0
    }

    /// Paragraph styles, one per hanging column count, for one font.
    @MainActor
    final class Styles {
        let spaceWidth: CGFloat
        let base: NSParagraphStyle
        private var cache: [Int: NSParagraphStyle] = [:]

        init(font: NSFont) {
            spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
            let style = NSMutableParagraphStyle()
            style.tabStops = []
            style.defaultTabInterval = spaceWidth * CGFloat(SoftWrap.tabWidth)
            style.lineBreakMode = .byWordWrapping
            base = style.copy() as! NSParagraphStyle
        }

        func style(columns: Int) -> NSParagraphStyle {
            guard columns > 0 else { return base }
            if let hit = cache[columns] { return hit }
            let style = base.mutableCopy() as! NSMutableParagraphStyle
            style.headIndent = CGFloat(columns) * spaceWidth
            cache[columns] = style
            return style
        }
    }

    /// Sets the base style over the whole text (wrap off, or a new font).
    @MainActor
    static func reset(_ storage: NSTextStorage, styles: Styles) {
        guard storage.length > 0 else { return }
        storage.beginEditing()
        storage.addAttribute(.paragraphStyle, value: styles.base, range: NSRange(location: 0, length: storage.length))
        storage.endEditing()
    }

    /// Hangs every line touching `range` (the whole text when nil). Runs
    /// of lines with the same indentation share one attribute run, so the
    /// common case (most lines at a few depths) stays a handful of calls.
    @MainActor
    static func apply(to storage: NSTextStorage, in range: NSRange? = nil, styles: Styles, markdown: Bool) {
        let text = storage.string as NSString
        let length = text.length
        guard length > 0 else { return }
        let target = range.map { NSRange(location: min($0.location, length), length: min($0.length, length - min($0.location, length))) }
            ?? NSRange(location: 0, length: length)
        let span = text.lineRange(for: target)
        storage.beginEditing()
        var runStart = span.location
        var runColumns = -1
        var location = span.location
        while location < NSMaxRange(span) {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            let columns = hangingColumns(in: text, lineRange: line, markdown: markdown)
            if columns != runColumns {
                if runColumns >= 0 {
                    storage.addAttribute(.paragraphStyle, value: styles.style(columns: runColumns), range: NSRange(location: runStart, length: location - runStart))
                }
                runStart = location
                runColumns = columns
            }
            location = NSMaxRange(line)
            if line.length == 0 { break }
        }
        if runColumns >= 0, location > runStart {
            storage.addAttribute(.paragraphStyle, value: styles.style(columns: runColumns), range: NSRange(location: runStart, length: location - runStart))
        }
        storage.endEditing()
    }
}
