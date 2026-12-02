import AppKit
import OrchestratorCore
import OrchestratorShared
import OrchestratorSyntax

/// Find in the CSV table, as in Numbers or Google Sheets: cell by cell,
/// row by row in the order shown (sorted, filtered, columns as dragged),
/// every matching piece of a cell tinted and the current one brighter, its
/// row selected and scrolled into view. Typing a query starts from the
/// selected row (else the top of the view). Replace rewrites the current
/// cell through the same in-place splice as editing it; Replace All is one
/// splice and one undo step. Headers aren't searched (they aren't cells
/// here, as they aren't editable).
@MainActor
final class CSVTableFinder: FindEngine {
    struct Match: Equatable, Sendable {
        /// Table row (display order) and its `table.rows` index.
        var row: Int
        var source: Int
        var column: Int
        /// In the cell's value (UTF-16).
        var range: NSRange
    }

    private struct Cell: Hashable {
        var source: Int
        var column: Int
    }

    weak var coordinator: CSVTableView.Coordinator?
    weak var session: FindSession?

    private(set) var matches: [Match] = []
    private var byCell: [Cell: [Int]] = [:]
    private var capped = false
    private(set) var current: Int?
    private var matcher: TextMatcher?
    /// Where typing searches from: a table row.
    private var originRow: Int?
    private var generation = 0

    init(coordinator: CSVTableView.Coordinator) {
        self.coordinator = coordinator
    }

    var isShowing: Bool { session?.isActive(self) ?? false }

    // MARK: FindEngine

    var canReplace: Bool { true }

    var selectionForFind: String? { nil }

    func search(_ matcher: TextMatcher?, mode: FindSearchMode) {
        run(matcher, select: mode == .typing ? .fromOrigin : .keep)
    }

    func step(forward: Bool) {
        guard !matches.isEmpty else { return NSSound.beep() }
        let index: Int
        if let current {
            index = (current + (forward ? 1 : matches.count - 1)) % matches.count
        } else {
            let row = coordinator?.tableView?.selectedRowIndexes.first ?? coordinator?.firstVisibleRow ?? 0
            let after = matches.firstIndex { $0.row >= row } ?? 0
            index = forward ? after : (after == 0 ? matches.count - 1 : after - 1)
        }
        select(index)
    }

    func replaceCurrent(_ matcher: TextMatcher, with replacement: String) {
        guard let current, let coordinator else { return step(forward: true) }
        let match = matches[current]
        let value = coordinator.table.value(row: match.source, column: match.column) as NSString
        let piece = matcher.replacement(forMatchAt: match.range, in: value, with: replacement)
        let updated = value.replacingCharacters(in: match.range, with: piece)
        coordinator.applyFindEdits([(match.source, match.column, updated)], actionName: "Replace")
        // Then the next match after the replaced piece.
        run(matcher, select: .after(row: match.row, column: match.column, location: match.range.location + (piece as NSString).length))
    }

    func replaceAll(_ matcher: TextMatcher, with replacement: String) {
        guard let coordinator, !matches.isEmpty else { return NSSound.beep() }
        var edits: [(row: Int, column: Int, value: String)] = []
        for cell in Set(matches.map { Cell(source: $0.source, column: $0.column) }) {
            let value = coordinator.table.value(row: cell.source, column: cell.column)
            let (updated, count) = matcher.replacingAll(in: value, with: replacement)
            if count > 0, updated != value { edits.append((cell.source, cell.column, updated)) }
        }
        guard !edits.isEmpty else { return NSSound.beep() }
        coordinator.applyFindEdits(edits, actionName: "Replace All")
        run(matcher, select: .keep)
    }

    func endFind() {
        generation += 1
        matcher = nil
        originRow = nil
        let had = !matches.isEmpty
        matches = []
        byCell = [:]
        current = nil
        if had { coordinator?.reloadVisibleRows() }
    }

    func focusContent() {
        guard let tableView = coordinator?.tableView else { return }
        tableView.window?.makeFirstResponder(tableView)
    }

    /// The table, its order or its columns changed: find again in place.
    func contentDidChange() {
        guard isShowing, let matcher else { return }
        run(matcher, select: .keep)
    }

    // MARK: Search

    private enum Select {
        case fromOrigin
        case keep
        case after(row: Int, column: Int, location: Int)
    }

    private func run(_ matcher: TextMatcher?, select rule: Select) {
        guard let coordinator else { return }
        self.matcher = matcher
        generation += 1
        guard let matcher else {
            apply([], capped: false, current: nil)
            return
        }
        if originRow == nil { originRow = coordinator.tableView?.selectedRowIndexes.first ?? coordinator.firstVisibleRow }
        let table = coordinator.table
        let order = coordinator.order
        let columns = coordinator.visibleColumns
        let generation = generation
        let previous = current.map { matches[$0] }
        let origin = originRow ?? 0
        Task { @MainActor [weak self] in
            let (found, capped) = await Task.detached(priority: .userInitiated) {
                Self.find(matcher, table: table, order: order, columns: columns)
            }.value
            guard let self, self.generation == generation else { return }
            var target: Int?
            switch rule {
            case .fromOrigin:
                target = found.isEmpty ? nil : (found.firstIndex { $0.row >= origin } ?? 0)
            case .keep:
                target = previous.flatMap { old in
                    found.firstIndex { $0.source == old.source && $0.column == old.column && $0.range.location == old.range.location }
                }
            case .after(let row, let column, let location):
                guard !found.isEmpty else { break }
                let columnOrder = Dictionary(columns.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
                let at = columnOrder[column] ?? 0
                target = found.firstIndex { match in
                    let c = columnOrder[match.column] ?? 0
                    return match.row > row || (match.row == row && (c > at || (c == at && match.range.location >= location)))
                } ?? 0
            }
            self.apply(found, capped: capped, current: target)
        }
    }

    /// Row-major through the shown rows and columns.
    nonisolated private static func find(_ matcher: TextMatcher, table: CSVTable, order: [Int], columns: [Int]) -> ([Match], Bool) {
        var found: [Match] = []
        for (row, source) in order.enumerated() {
            for column in columns {
                let value = table.value(row: source, column: column)
                if value.isEmpty { continue }
                for range in matcher.ranges(in: value, limit: TextMatcher.limit - found.count) {
                    found.append(Match(row: row, source: source, column: column, range: range))
                }
                if found.count >= TextMatcher.limit { return (found, true) }
            }
        }
        return (found, false)
    }

    private func apply(_ found: [Match], capped: Bool, current target: Int?) {
        matches = found
        self.capped = capped
        byCell = [:]
        for (index, match) in found.enumerated() {
            byCell[Cell(source: match.source, column: match.column), default: []].append(index)
        }
        current = nil
        if let target {
            select(target)
        } else {
            coordinator?.reloadVisibleRows()
            report()
        }
    }

    private func select(_ index: Int) {
        guard matches.indices.contains(index), let coordinator else { return }
        current = index
        let match = matches[index]
        originRow = match.row
        coordinator.reveal(row: match.row, column: match.column)
        coordinator.reloadVisibleRows()
        report()
    }

    private func report() {
        session?.report(index: current.map { $0 + 1 } ?? 0, total: matches.count, capped: capped)
    }

    // MARK: Drawing (`CSVTableView`)

    /// The cell's matches (in its value) and which of them is current.
    func highlights(source: Int, column: Int) -> [(range: NSRange, current: Bool)] {
        guard isShowing, let indices = byCell[Cell(source: source, column: column)] else { return [] }
        return indices.map { (matches[$0].range, $0 == current) }
    }
}
