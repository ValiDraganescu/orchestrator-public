import AppKit
import OrchestratorCore
import OrchestratorShared
import OrchestratorSyntax

/// Find in the JSON tree, as a tree viewer does it: keys and values in
/// document order, closed branches included. Stepping to a match opens
/// the branches above it, selects its row and scrolls to it; every
/// matching piece of a key or value is tinted, the current one brighter.
/// Typing a query starts from the selected row. Read-only (no Replace):
/// the tree is a view of the text, which the editor edits.
@MainActor
final class JSONTreeFinder: FindEngine {
    enum Part: Sendable {
        case key
        case value
    }

    struct Match: @unchecked Sendable {
        var node: JSONNode
        var part: Part
        /// In the part's text as the row shows it (`JSONTreeFinder.text`).
        var range: NSRange
        /// The node's place in document order.
        var ordinal: Int
    }

    weak var coordinator: JSONTreeView.Coordinator?
    weak var session: FindSession?

    private var matches: [Match] = []
    private var byNode: [ObjectIdentifier: [Int]] = [:]
    private var capped = false
    private var current: Int?
    private var matcher: TextMatcher?
    private var generation = 0

    init(coordinator: JSONTreeView.Coordinator) {
        self.coordinator = coordinator
    }

    var isShowing: Bool { session?.isActive(self) ?? false }

    /// What a row shows for a key (a key that's empty or holds a line
    /// break shows its source spelling) and for a scalar's value.
    nonisolated static func text(of node: JSONNode, _ part: Part) -> String? {
        switch part {
        case .key:
            guard let key = node.key else { return nil }
            return key.contains { (ch: Character) in ch.isNewline } || key.isEmpty ? (node.rawKey ?? key) : key
        case .value:
            return node.isContainer ? nil : node.raw
        }
    }

    // MARK: FindEngine

    var canReplace: Bool { false }
    var selectionForFind: String? { nil }

    func search(_ matcher: TextMatcher?, mode: FindSearchMode) {
        guard let coordinator else { return }
        self.matcher = matcher
        generation += 1
        guard let matcher, let root = coordinator.root else {
            apply([], capped: false, current: nil)
            return
        }
        let generation = generation
        let previous = current.map { (path: matches[$0].node.path, part: matches[$0].part, location: matches[$0].range.location) }
        let selectedPath = coordinator.selectedNode?.path
        Task { @MainActor [weak self] in
            let (found, capped, selectedOrdinal) = await Task.detached(priority: .userInitiated) {
                Self.find(matcher, in: root, selectedPath: selectedPath)
            }.value
            guard let self, self.generation == generation else { return }
            var target: Int?
            switch mode {
            case .typing:
                if !found.isEmpty { target = found.firstIndex { $0.ordinal >= (selectedOrdinal ?? 0) } ?? 0 }
            case .refresh:
                target = previous.flatMap { old in
                    found.firstIndex { $0.node.path == old.path && $0.part == old.part && $0.range.location == old.location }
                }
            }
            self.apply(found, capped: capped, current: target)
        }
    }

    func step(forward: Bool) {
        guard !matches.isEmpty else { return NSSound.beep() }
        let index: Int
        if let current {
            index = (current + (forward ? 1 : matches.count - 1)) % matches.count
        } else {
            index = forward ? 0 : matches.count - 1
        }
        select(index)
    }

    func replaceCurrent(_ matcher: TextMatcher, with replacement: String) {}
    func replaceAll(_ matcher: TextMatcher, with replacement: String) {}

    func endFind() {
        generation += 1
        matcher = nil
        let had = !matches.isEmpty
        matches = []
        byNode = [:]
        current = nil
        if had { coordinator?.reloadVisibleRows() }
    }

    func focusContent() {
        guard let outline = coordinator?.outline else { return }
        outline.window?.makeFirstResponder(outline)
    }

    /// A reparse: find again, staying on the same match.
    func contentDidChange() {
        guard isShowing, let matcher else { return }
        search(matcher, mode: .refresh)
    }

    // MARK: Search

    /// Pre-order: a node's key, its value, then its children.
    nonisolated private static func find(_ matcher: TextMatcher, in root: JSONNode, selectedPath: String?) -> ([Match], Bool, Int?) {
        var found: [Match] = []
        var ordinal = 0
        var selectedOrdinal: Int?
        var stack = [root]
        while let node = stack.popLast() {
            if selectedOrdinal == nil, let selectedPath, node.path == selectedPath { selectedOrdinal = ordinal }
            for part in [Part.key, .value] {
                guard let text = text(of: node, part) else { continue }
                for range in matcher.ranges(in: text, limit: TextMatcher.limit - found.count) {
                    found.append(Match(node: node, part: part, range: range, ordinal: ordinal))
                }
                if found.count >= TextMatcher.limit { return (found, true, selectedOrdinal) }
            }
            ordinal += 1
            stack.append(contentsOf: node.children.reversed())
        }
        return (found, false, selectedOrdinal)
    }

    private func apply(_ found: [Match], capped: Bool, current target: Int?) {
        matches = found
        self.capped = capped
        byNode = [:]
        for (index, match) in found.enumerated() {
            byNode[ObjectIdentifier(match.node), default: []].append(index)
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
        guard matches.indices.contains(index) else { return }
        current = index
        coordinator?.reveal(matches[index].node)
        coordinator?.reloadVisibleRows()
        report()
    }

    private func report() {
        session?.report(index: current.map { $0 + 1 } ?? 0, total: matches.count, capped: capped)
    }

    // MARK: Drawing (`JSONTreeView`)

    /// The node's matches in `part` and which is current.
    func highlights(for node: JSONNode, _ part: Part) -> [(range: NSRange, current: Bool)] {
        guard isShowing, let indices = byNode[ObjectIdentifier(node)] else { return [] }
        return indices.compactMap { matches[$0].part == part ? (matches[$0].range, $0 == current) : nil }
    }
}
