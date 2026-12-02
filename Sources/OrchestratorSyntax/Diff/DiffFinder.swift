import AppKit
import Combine
import OrchestratorShared

/// Find in the diff, as in GitHub's or VS Code's diff: the lines' text
/// (removed, added and context alike, not the gutters or hunk headers),
/// every match tinted, the current one brighter and scrolled to the
/// middle. Typing a query starts at the dragged selection, else the top.
/// The diff reloads under it (the file viewer re-reads it every few
/// seconds); the search follows, staying on its match. Read-only.
@MainActor
final class DiffFinder: ObservableObject, FindEngine {
    struct Match: Equatable, Sendable {
        var row: Int
        var range: NSRange
    }

    weak var session: FindSession?
    var layout: DiffLayout?
    /// The dragged selection's first row, where typing searches from.
    var originRow: () -> Int? = { nil }

    @Published private(set) var byRow: [Int: [(range: NSRange, current: Bool)]] = [:]
    /// The row to scroll to, bumped per step.
    @Published private(set) var scrollRequest: (row: Int, token: Int)?

    private var matches: [Match] = []
    private var capped = false
    private var current: Int?
    private var generation = 0

    var isShowing: Bool { session?.isActive(self) ?? false }

    // MARK: FindEngine

    var canReplace: Bool { false }
    var selectionForFind: String? { nil }

    func search(_ matcher: TextMatcher?, mode: FindSearchMode) {
        generation += 1
        guard let matcher, let layout else {
            apply([], capped: false, current: nil)
            return
        }
        let generation = generation
        let previous = current.map { matches[$0] }
        let origin = originRow() ?? 0
        Task { @MainActor [weak self] in
            let (found, capped) = await Task.detached(priority: .userInitiated) { Self.find(matcher, in: layout) }.value
            guard let self, self.generation == generation else { return }
            var target: Int?
            switch mode {
            case .typing:
                if !found.isEmpty { target = found.firstIndex { $0.row >= origin } ?? 0 }
            case .refresh:
                target = previous.flatMap { found.firstIndex(of: $0) }
            }
            self.apply(found, capped: capped, current: target)
        }
    }

    func step(forward: Bool) {
        guard !matches.isEmpty else { return NSSound.beep() }
        let index = current.map { ($0 + (forward ? 1 : matches.count - 1)) % matches.count } ?? (forward ? 0 : matches.count - 1)
        select(index)
    }

    func replaceCurrent(_ matcher: TextMatcher, with replacement: String) {}
    func replaceAll(_ matcher: TextMatcher, with replacement: String) {}

    func endFind() {
        generation += 1
        matches = []
        current = nil
        if !byRow.isEmpty { byRow = [:] }
    }

    func focusContent() {}

    /// Another layout of the diff (a reload, another file).
    func layoutDidChange(_ layout: DiffLayout) {
        self.layout = layout
        guard isShowing, let matcher = session?.matcher else { return }
        search(matcher, mode: .refresh)
    }

    // MARK: Search

    nonisolated private static func find(_ matcher: TextMatcher, in layout: DiffLayout) -> ([Match], Bool) {
        var found: [Match] = []
        for row in layout.rows {
            guard let line = row.line, !line.text.isEmpty else { continue }
            for range in matcher.ranges(in: line.text, limit: TextMatcher.limit - found.count) {
                found.append(Match(row: row.index, range: range))
            }
            if found.count >= TextMatcher.limit { return (found, true) }
        }
        return (found, false)
    }

    private func apply(_ found: [Match], capped: Bool, current target: Int?) {
        matches = found
        self.capped = capped
        current = nil
        if let target {
            select(target)
        } else {
            publish()
            report()
        }
    }

    private func select(_ index: Int) {
        guard matches.indices.contains(index) else { return }
        current = index
        publish()
        scrollRequest = (matches[index].row, (scrollRequest?.token ?? 0) + 1)
        report()
    }

    private func publish() {
        var rows: [Int: [(range: NSRange, current: Bool)]] = [:]
        for (index, match) in matches.enumerated() {
            rows[match.row, default: []].append((match.range, index == current))
        }
        byRow = rows
    }

    private func report() {
        session?.report(index: current.map { $0 + 1 } ?? 0, total: matches.count, capped: capped)
    }
}
