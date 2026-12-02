// ORCHESTRATOR PATCH (whole file): display-time row folding.
//
// A row folder recognises runs of rows to hide (Orchestrator folds Claude
// Code's edit diffs). The parser keeps writing the real buffer untouched;
// the view reads `Terminal.displayBuffer`, which becomes a copy of the
// normal buffer's row list without the hidden rows, sharing the same
// `BufferLine` objects. Each fold's summary row stays, with a label added
// at its end; clicking it expands or collapses the fold.
//
// The program never sees any of this: cursor movement, scrolling and
// repaints all happen in the real buffer, and the folded copy is rebuilt
// from it whenever output arrives or the viewport moves.

import Foundation

/// One fold: the row that stays visible and the rows after it to hide.
public struct TerminalRowFold: Equatable {
    public var summaryRow: Int
    /// Starts right after `summaryRow`.
    public var hidden: Range<Int>

    public init(summaryRow: Int, hidden: Range<Int>) {
        self.summaryRow = summaryRow
        self.hidden = hidden
    }
}

/// Decides what folds. Called on the main thread while the view draws.
public protocol TerminalRowFolder: AnyObject {
    /// A small code for one row's role, from its text (trailing blanks
    /// trimmed). Asked again only when the row changes.
    func rowKind(_ text: String) -> UInt8
    /// The folds over every row's kind, oldest row first, in row order.
    func folds(in kinds: [UInt8]) -> [TerminalRowFold]
    /// The text added to a fold's summary row.
    func label(hiddenRows: Int, expanded: Bool) -> String
}

final class RowFoldingState {
    var folder: TerminalRowFolder?
    var suspended = false
    var dirty = true
    /// Inside `parse`: the view's mid-parse reads (scroller updates on every
    /// scrolled line) get the last build instead of a rebuild per line.
    var parsing = 0
    /// The live buffer's shape when `display` was built.
    var signature: [Int] = []
    var display: Buffer?
    var displayToLive: [Int] = []
    var liveToDisplay: [Int] = []
    /// Each fold's summary: its display row and its live row, in order.
    var summaryDisplayRows: [Int] = []
    var summaryLiveRows: [Int] = []
    var kinds: [UInt8] = []

    /// The live summary row shown on this display row, if it's one.
    func summary(atDisplayRow row: Int) -> Int? {
        var low = 0, high = summaryDisplayRows.count
        while low < high {
            let mid = (low + high) / 2
            if summaryDisplayRows[mid] < row { low = mid + 1 } else { high = mid }
        }
        return low < summaryDisplayRows.count && summaryDisplayRows[low] == row ? summaryLiveRows[low] : nil
    }
    var padding: [BufferLine] = []
}

extension Terminal {
    /// Folds rows the folder picks out of the normal buffer's display.
    /// Nil shows the buffer as is.
    public var rowFolder: TerminalRowFolder? {
        get { rowFolding.folder }
        set { rowFolding.folder = newValue; rowFolding.dirty = true }
    }

    /// Shows every row while true (a find bar searching the whole buffer).
    public var rowFoldingSuspended: Bool {
        get { rowFolding.suspended }
        set {
            guard newValue != rowFolding.suspended else { return }
            rowFolding.suspended = newValue
            rowFolding.dirty = true
        }
    }

    /// The live buffer row a display row shows (a fold's summary for its label row).
    public func bufferRow(forDisplayRow row: Int) -> Int {
        _ = displayBuffer
        let map = rowFolding.displayToLive
        guard rowFolding.display != nil, !map.isEmpty else { return row }
        return map[max(0, min(row, map.count - 1))]
    }

    /// The display row showing a live buffer row (a hidden row shows as its fold's summary).
    public func displayRow(forBufferRow row: Int) -> Int {
        _ = displayBuffer
        let map = rowFolding.liveToDisplay
        guard rowFolding.display != nil, !map.isEmpty else { return row }
        return map[max(0, min(row, map.count - 1))]
    }

    /// Expands or collapses the fold whose summary is on this display row.
    /// False when the row isn't a fold's summary.
    @discardableResult
    public func toggleFold(atDisplayRow row: Int) -> Bool {
        _ = displayBuffer
        guard rowFolding.display != nil, let live = rowFolding.summary(atDisplayRow: row) else { return false }
        let line = buffer.lines[live]
        line.foldExpanded.toggle()
        rowFolding.dirty = true
        return true
    }

    /// Expands or collapses every fold.
    public func setAllFolds(expanded: Bool) {
        _ = displayBuffer
        for live in rowFolding.summaryLiveRows {
            buffer.lines[live].foldExpanded = expanded
        }
        rowFolding.dirty = true
    }

    /// The rows the view shows (scrollback included), as text.
    public func displayedRows() -> [String] {
        let display = displayBuffer
        return (0..<display.lines.count).map { display.lines[$0].translateToString(trimRight: true) }
    }

    /// The display row at the top of the viewport.
    public var displayTopRow: Int { displayBuffer.yDisp }

    /// Whether this display row is a fold's summary.
    public func isFoldSummary(displayRow row: Int) -> Bool {
        _ = displayBuffer
        return rowFolding.display != nil && rowFolding.summary(atDisplayRow: row) != nil
    }

    func foldedDisplayBuffer() -> Buffer {
        let state = rowFolding
        guard state.folder != nil, !state.suspended, buffer === normalBuffer else {
            if state.display != nil { state.display = nil; state.summaryDisplayRows = []; state.summaryLiveRows = [] }
            return buffer
        }
        // Also when the last build found nothing to fold (`display` is nil,
        // the usual case): a rebuild per scrolled line over a full
        // scrollback made a burst of output quadratic.
        if state.parsing > 0, !state.signature.isEmpty { return state.display ?? buffer }
        let live = buffer
        let signature = [live.lines.count, live.yBase, live.yDisp, live.x, live.y, cols, rows, live.linesTop]
        if state.dirty || signature != state.signature {
            state.dirty = false
            state.signature = signature
            rebuildFoldedDisplay()
        }
        return state.display ?? buffer
    }

    /// A scroll on the folded view: moves the live viewport to the row the
    /// display row shows. False when nothing is folded.
    func setFoldedViewYDisp(_ newValue: Int) -> Bool {
        _ = displayBuffer
        guard let display = rowFolding.display else { return false }
        let target = max(0, min(newValue, display.yBase))
        buffer.yDisp = target >= display.yBase ? buffer.yBase : rowFolding.displayToLive[target]
        display.yDisp = target
        rowFolding.signature = [buffer.lines.count, buffer.yBase, buffer.yDisp, buffer.x, buffer.y, cols, rows, buffer.linesTop]
        return true
    }

    private func rebuildFoldedDisplay() {
        let state = rowFolding
        guard let folder = state.folder else { state.display = nil; return }
        let live = buffer
        let lines = live.lines
        let n = lines.count

        state.kinds.removeAll(keepingCapacity: true)
        state.kinds.reserveCapacity(n)
        for i in 0..<n {
            let line = lines[i]
            if line.foldKindGeneration != line.generation {
                let kind = folder.rowKind(line.translateToString(trimRight: true))
                if kind != line.foldKind { line.foldExpanded = false }
                line.foldKind = kind
                line.foldKindGeneration = line.generation
            }
            state.kinds.append(line.foldKind)
        }
        let folds = folder.folds(in: state.kinds).filter {
            $0.summaryRow >= 0 && $0.hidden.lowerBound == $0.summaryRow + 1 && $0.hidden.upperBound <= n && !$0.hidden.isEmpty
        }
        guard !folds.isEmpty else {
            state.display = nil
            state.summaryDisplayRows = []
            state.summaryLiveRows = []
            return
        }

        var out: [BufferLine?] = []
        out.reserveCapacity(n)
        var displayToLive: [Int] = []
        displayToLive.reserveCapacity(n)
        var liveToDisplay = [Int](repeating: 0, count: n)
        var summaryDisplayRows: [Int] = []
        var summaryLiveRows: [Int] = []
        summaryDisplayRows.reserveCapacity(folds.count)
        summaryLiveRows.reserveCapacity(folds.count)
        var f = 0
        var i = 0
        while i < n {
            while f < folds.count && folds[f].summaryRow < i { f += 1 }
            if f < folds.count && folds[f].summaryRow == i {
                let fold = folds[f]
                let summary = lines[i]
                let expanded = summary.foldExpanded
                let key = summary.foldLabelKey
                let labelled: BufferLine
                if let cached = summary.foldLabel, key.generation == summary.generation,
                   key.expanded == expanded, key.hidden == fold.hidden.count {
                    labelled = cached
                } else {
                    labelled = labelLine(summary, text: folder.label(hiddenRows: fold.hidden.count, expanded: expanded))
                    summary.foldLabel = labelled
                    summary.foldLabelKey = (summary.generation, expanded, fold.hidden.count)
                }
                liveToDisplay[i] = out.count
                summaryDisplayRows.append(out.count)
                summaryLiveRows.append(i)
                displayToLive.append(i)
                out.append(labelled)
                i += 1
                if !expanded {
                    for h in fold.hidden { liveToDisplay[h] = out.count - 1 }
                    i = fold.hidden.upperBound
                }
                f += 1
                continue
            }
            liveToDisplay[i] = out.count
            displayToLive.append(i)
            out.append(lines[i])
            i += 1
        }
        // Fewer rows than the screen: pad below, like a fresh terminal.
        if state.padding.first?.count != cols { state.padding = [] }
        var pad = 0
        while out.count < rows {
            if pad == state.padding.count { state.padding.append(live.getBlankLine(attribute: CharData.defaultAttr)) }
            out.append(state.padding[pad])
            displayToLive.append(n - 1)
            pad += 1
        }

        let display: Buffer
        if let existing = state.display, existing.cols == cols, existing.rows == rows {
            display = existing
        } else {
            display = Buffer(cols: cols, rows: rows, tabStopWidth: tabStopWidth, scrollback: 0)
            display.scroll = { _ in }
        }
        display.lines.adopt(out)
        let bottom = liveToDisplay[min(n - 1, live.yBase + rows - 1)]
        let base = max(0, max(bottom, rows - 1) - rows + 1)
        display.yBase = base
        display.yDisp = live.yDisp >= live.yBase ? base : min(base, liveToDisplay[max(0, min(n - 1, live.yDisp))])
        display.x = live.x
        let cursorRow = liveToDisplay[max(0, min(n - 1, live.yBase + live.y))]
        display.y = max(0, min(rows - 1, cursorRow - base))
        display.linesTop = live.linesTop
        display.scrollTop = 0
        display.scrollBottom = rows - 1

        state.display = display
        state.displayToLive = displayToLive
        state.liveToDisplay = liveToDisplay
        state.summaryDisplayRows = summaryDisplayRows
        state.summaryLiveRows = summaryLiveRows
    }

    /// A copy of `line` with `text` written after its last character, dimmed.
    private func labelLine(_ line: BufferLine, text: String) -> BufferLine {
        let copy = BufferLine(from: line)
        var end = 0
        for col in stride(from: copy.count - 1, through: 0, by: -1) {
            let cell = copy[col]
            if cell.code != 0 && cell.code != 32 { end = col + 1; break }
        }
        let attribute = Attribute(fg: .trueColor(red: 128, green: 153, blue: 184), bg: .defaultColor, style: .none)
        var col = end
        for scalar in "  \(text)".unicodeScalars where col < copy.count {
            copy[col] = CharData(attribute: attribute, scalar: scalar)
            col += 1
        }
        return copy
    }
}
