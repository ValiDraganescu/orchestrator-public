import Foundation

/// Syntax runs per diff layout, computed once and kept, so a diff opened
/// again (or preloaded, `prewarm`) shows its colors on the first frame.
/// Thread-safe: preloads compute off the main actor, the view reads on it.
public final class DiffHighlights: @unchecked Sendable {
    public static let shared = DiffHighlights()

    public typealias Runs = [Int: [(range: Range<Int>, name: String)]]

    private let lock = NSLock()
    private var byLayout: [UUID: Runs] = [:]
    private var order: [UUID] = []
    /// Layouts kept; a review's files fit many times over.
    private let capacity = 600

    /// The runs if computed, without computing.
    public func cached(_ layout: DiffLayout) -> Runs? {
        lock.withLock { byLayout[layout.id] }
    }

    /// The runs, computed now if missing (call off the main actor).
    @discardableResult
    public func prewarm(_ layout: DiffLayout) -> Runs {
        if let hit = cached(layout) { return hit }
        let runs = Self.compute(layout)
        lock.withLock {
            if byLayout[layout.id] == nil {
                byLayout[layout.id] = runs
                order.append(layout.id)
                if order.count > capacity { byLayout[order.removeFirst()] = nil }
            }
        }
        return runs
    }

    /// Row index → runs, by the file's language; empty without a grammar.
    static func compute(_ layout: DiffLayout) -> Runs {
        guard let language = SyntaxLanguage.detect(path: layout.path) else { return [:] }
        let rows = layout.rows.compactMap { row -> (Int, String)? in
            guard let line = row.line else { return nil }
            return (row.index, line.text)
        }
        let names = SyntaxHighlighter.lineColors(rows.map(\.1), language: language)
        var out: Runs = [:]
        for (i, runs) in names.enumerated() where !runs.isEmpty { out[rows[i].0] = runs }
        return out
    }
}
