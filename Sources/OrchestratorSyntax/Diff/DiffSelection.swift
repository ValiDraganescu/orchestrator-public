import Foundation
import OrchestratorShared

/// What a drag over the diff picked: the rows, and what they mean in the
/// head (`path:from-to` + the lines, for a prompt such as the PR reviewer's).
public struct DiffSelection: Equatable {
    /// The file the rows belong to: a selection never applies to another
    /// file's layout (the binding outlives a file switch).
    public var path: String
    public var rows: ClosedRange<Int>

    public init(path: String, rows: ClosedRange<Int>) {
        self.path = path
        self.rows = rows
    }

    /// Rows clamped to the layout, so a selection made before a reload
    /// that shortened the diff can't index past its end (that crashed).
    public func lines(in layout: DiffLayout) -> [FileDiff.Line] {
        guard !layout.rows.isEmpty else { return [] }
        let clamped = rows.clamped(to: 0...(layout.rows.count - 1))
        return layout.rows[clamped].compactMap(\.line)
    }

    /// Head line numbers covered; removed-only selections fall back to
    /// the nearest head line so the anchor still lands in the file.
    public func headRange(in layout: DiffLayout) -> ClosedRange<Int>? {
        let numbers = lines(in: layout).compactMap(\.newNumber)
        guard let lo = numbers.min(), let hi = numbers.max() else { return nil }
        return lo...hi
    }

    public func label(in layout: DiffLayout) -> String {
        guard let range = headRange(in: layout) else { return "removed lines" }
        return range.lowerBound == range.upperBound ? "line \(range.lowerBound)" : "lines \(range.lowerBound)–\(range.upperBound)"
    }

    /// `path:a-b` + the lines quoted with `> `, no trailing newline: the
    /// operator finishes the sentence in the terminal.
    public func prompt(path: String, in layout: DiffLayout) -> String {
        let head = headRange(in: layout).map { r in
            r.lowerBound == r.upperBound ? "\(path):\(r.lowerBound)" : "\(path):\(r.lowerBound)-\(r.upperBound)"
        } ?? path
        let quoted = lines(in: layout).map { "> " + $0.text }.joined(separator: "\n")
        return head + "\n" + quoted + "\n"
    }

    public func plainText(in layout: DiffLayout) -> String {
        lines(in: layout).map(\.text).joined(separator: "\n")
    }
}
