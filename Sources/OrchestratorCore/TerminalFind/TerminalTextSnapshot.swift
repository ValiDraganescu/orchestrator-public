import Foundation
import SwiftTerm

/// A terminal's scrollback as plain text, for counting find matches off
/// the main actor. SwiftTerm's own `searchMatchSummary` re-walks the
/// buffer cell by cell on main (≈170ms for a full 50k-line scrollback in
/// release); capturing this costs ≈40ms once per output burst, and the
/// regex scan over it a few ms on a background queue.
///
/// Rows are SwiftTerm's buffer rows (0 = the oldest line kept), the same
/// coordinates its search results and selection use. A row that fills
/// the full width is taken as wrapped and joined with the next, like
/// SwiftTerm's search joins wrapped rows (its `isWrapped` flag isn't
/// public), so a match across the wrap still counts.
struct TerminalTextSnapshot: Sendable {
    /// Logical lines joined by "\n".
    let text: String
    /// UTF-16 offset of each logical line in `text`.
    let lineStarts: [Int]
    /// Buffer row each logical line starts on.
    let lineRows: [Int]
    let cols: Int

    static func capture(_ terminal: Terminal) -> TerminalTextSnapshot {
        let cols = max(terminal.cols, 1)
        let top = terminal.buffer.totalLinesTrimmed
        var text = ""
        var lineStarts: [Int] = []
        var lineRows: [Int] = []
        var offset = 0
        var joining = false
        var row = 0
        while let line = terminal.getScrollInvariantLine(row: top + row) {
            let s = line.translateToString(trimRight: true)
            if !joining {
                if !lineStarts.isEmpty {
                    text += "\n"
                    offset += 1
                }
                lineStarts.append(offset)
                lineRows.append(row)
            }
            text += s
            offset += s.utf16.count
            joining = s.count >= cols
            row += 1
        }
        return TerminalTextSnapshot(text: text, lineStarts: lineStarts, lineRows: lineRows, cols: cols)
    }

    /// Match starts, oldest first, capped at `limit`; nil for a regex that
    /// doesn't compile. Literal unless `regex`; case-insensitive unless
    /// `caseSensitive`, as SwiftTerm's search.
    func matches(of query: String, caseSensitive: Bool, regex: Bool, limit: Int) -> [Position]? {
        guard !query.isEmpty else { return [] }
        let pattern = regex ? query : NSRegularExpression.escapedPattern(for: query)
        let options: NSRegularExpression.Options = caseSensitive ? [.anchorsMatchLines] : [.anchorsMatchLines, .caseInsensitive]
        guard let expression = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        var found: [Position] = []
        let ns = text as NSString
        expression.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { match, _, stop in
            guard let match, match.range.length > 0 else { return }
            found.append(position(ofUTF16: match.range.location))
            if found.count >= limit { stop.pointee = true }
        }
        return found
    }

    /// Where a text offset sits in the buffer. Columns count UTF-16 units,
    /// which match cells for everything but wide and astral characters.
    func position(ofUTF16 location: Int) -> Position {
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= location { low = mid } else { high = mid - 1 }
        }
        let inLine = location - lineStarts[low]
        return Position(col: inLine % cols, row: lineRows[low] + inLine / cols)
    }

    /// 1-based index of the match at or just before `start` (the current
    /// match's selection), 0 when there is none.
    static func index(of start: Position?, in matches: [Position]) -> Int {
        guard let start else { return 0 }
        var low = 0
        var high = matches.count
        while low < high {
            let mid = (low + high) / 2
            let m = matches[mid]
            if m.row < start.row || (m.row == start.row && m.col <= start.col) { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
