import Foundation
import OrchestratorShared

/// A `FileDiff`'s rows as the diff view lays them out: each hunk's header
/// row, then its lines, flattened into one list so a drag maps to row
/// indices, with the row of every head line number for scrolling to it.
public struct DiffLayout: Sendable {
    public enum Row: Hashable, Sendable {
        /// `hidden`: the unchanged head lines left out above this hunk (nil
        /// when unknown, e.g. a whole-file hunk).
        case hunk(index: Int, header: String, section: String, hidden: Int?)
        case line(index: Int, FileDiff.Line)

        public var index: Int {
            switch self {
            case .hunk(let i, _, _, _), .line(let i, _): return i
            }
        }

        public var line: FileDiff.Line? {
            if case .line(_, let l) = self { return l }
            return nil
        }
    }

    /// One row of the split (side-by-side) view, by `rows` index: a hunk
    /// header across both sides, or a base line (left) beside a head line
    /// (right). A context line is the same row on both sides; a run of
    /// removed lines pairs with the added run after it, line by line, the
    /// shorter side padded with blanks.
    public enum SplitRow: Hashable, Sendable {
        case hunk(Int)
        case pair(left: Int?, right: Int?)

        /// The smallest `rows` index it shows: its identity.
        public var id: Int { indices.first ?? 0 }

        /// The `rows` indices it shows, ascending, without repeats.
        public var indices: [Int] {
            switch self {
            case .hunk(let i): return [i]
            case .pair(let l, let r):
                if let l, let r { return l == r ? [l] : [min(l, r), max(l, r)] }
                return [l, r].compactMap { $0 }
            }
        }
    }

    /// New per layout: the view re-highlights when it changes.
    public let id = UUID()
    public let path: String
    public let rows: [Row]
    /// Row index by head (new) line number.
    public let rowByNewLine: [Int: Int]
    /// The longest line, in characters (sizes the rows when not wrapping).
    public let widestLine: Int
    public let splitRows: [SplitRow]
    /// Position in `splitRows` by `rows` index.
    public let splitPosition: [Int: Int]

    public init(diff: FileDiff) {
        var rows: [Row] = []
        var byLine: [Int: Int] = [:]
        var widest = 0
        for (hunk, hidden) in zip(diff.hunks, diff.hiddenAbove) {
            rows.append(.hunk(index: rows.count, header: hunk.header, section: hunk.section, hidden: hidden))
            for line in hunk.lines {
                if let n = line.newNumber { byLine[n] = rows.count }
                widest = max(widest, line.text.count)
                rows.append(.line(index: rows.count, line))
            }
        }
        self.path = diff.path
        self.rows = rows
        self.rowByNewLine = byLine
        self.widestLine = widest
        let split = Self.pair(rows)
        self.splitRows = split
        var position: [Int: Int] = [:]
        for (p, row) in split.enumerated() { for i in row.indices { position[i] = p } }
        self.splitPosition = position
    }

    static func pair(_ rows: [Row]) -> [SplitRow] {
        var out: [SplitRow] = []
        var removed: [Int] = []
        var added: [Int] = []
        func flush() {
            for k in 0..<max(removed.count, added.count) {
                out.append(.pair(left: k < removed.count ? removed[k] : nil, right: k < added.count ? added[k] : nil))
            }
            removed = []
            added = []
        }
        for row in rows {
            switch row {
            case .hunk(let i, _, _, _):
                flush()
                out.append(.hunk(i))
            case .line(let i, let line):
                switch line.kind {
                case .context:
                    flush()
                    out.append(.pair(left: i, right: i))
                case .removed:
                    // A removal after additions starts a new change block.
                    if !added.isEmpty { flush() }
                    removed.append(i)
                case .added:
                    added.append(i)
                }
            }
        }
        flush()
        return out
    }

    /// The `rows` range a drag from one split row to another covers.
    public func rows(splitFrom a: Int, to b: Int) -> ClosedRange<Int>? {
        let lo = min(a, b), hi = max(a, b)
        guard splitRows.indices.contains(lo), splitRows.indices.contains(hi),
              let first = splitRows[lo].indices.first, let last = splitRows[hi].indices.last else { return nil }
        return first...last
    }

    /// The head lines `from...to`, as they appear in the diff.
    public func lines(newRange range: ClosedRange<Int>) -> [FileDiff.Line] {
        rows.compactMap { row in
            guard let line = row.line, let n = line.newNumber, range.contains(n) else { return nil }
            return line
        }
    }

    /// The head line a row stands for: its own, else the next one (a
    /// removal opens the line that took its place), else the line after the
    /// last one.
    public func headLine(atRow row: Int) -> Int? {
        guard rows.indices.contains(row) else { return nil }
        if let n = rows[row].line?.newNumber { return n }
        for later in rows[row...] { if let n = later.line?.newNumber { return n } }
        for earlier in rows[..<row].reversed() { if let n = earlier.line?.newNumber { return n + 1 } }
        return 1
    }

    /// The first added or removed line's row.
    public var firstChangeRow: Int? {
        rows.first { $0.line.map { $0.kind != .context } ?? false }?.index
    }
}
