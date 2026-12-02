import AppKit
import OrchestratorShared
import OrchestratorSyntax
import PDFKit

/// Find in a PDF, as Preview does: every match on every page tinted, the
/// current one brighter and selected (so ⌘C copies it), its page scrolled
/// to. Typing a query starts on the page in view. The pages' text is read
/// once per document, off the main actor, from a second copy of the file
/// (a `PDFDocument` is not shared across threads); then the search runs
/// off the main actor too. Read-only.
@MainActor
final class PDFFinder: FindEngine {
    struct Match: Equatable, Sendable {
        var page: Int
        var range: NSRange
    }

    weak var view: PDFPreviewView?
    weak var session: FindSession?
    /// The file, for reading the text off the main actor.
    var path: String?

    private var texts: (document: ObjectIdentifier, pages: [String])?
    private var matches: [Match] = []
    private var selections: [PDFSelection] = []
    private var capped = false
    private var current: Int?
    private var generation = 0

    init(view: PDFPreviewView) {
        self.view = view
    }

    var isShowing: Bool { session?.isActive(self) ?? false }

    // MARK: FindEngine

    var canReplace: Bool { false }

    var selectionForFind: String? {
        guard let text = view?.currentSelection?.string?.trimmingCharacters(in: .whitespaces),
              !text.isEmpty, text.count <= 1000, !text.contains(where: \.isNewline) else { return nil }
        return text
    }

    func search(_ matcher: TextMatcher?, mode: FindSearchMode) {
        generation += 1
        guard let matcher, let view, let document = view.document else {
            apply([], capped: false, current: nil)
            return
        }
        let generation = generation
        let previous = current.map { matches[$0] }
        let startPage = view.currentPage.map { document.index(for: $0) } ?? 0
        let id = ObjectIdentifier(document)
        let cached = texts?.document == id ? texts?.pages : nil
        let path = path
        Task { @MainActor [weak self] in
            var pages = cached
            if pages == nil, let path {
                pages = await Task.detached(priority: .userInitiated) { Self.pageTexts(url: URL(fileURLWithPath: path)) }.value
            }
            guard let self, self.generation == generation, self.view?.document === document else { return }
            // Not on disk (or not the same file any more): read this copy here.
            if pages == nil || pages?.count != document.pageCount {
                pages = (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
            }
            let texts = pages ?? []
            self.texts = (id, texts)
            let (found, capped) = await Task.detached(priority: .userInitiated) { Self.find(matcher, in: texts) }.value
            guard self.generation == generation, self.view?.document === document else { return }
            var target: Int?
            switch mode {
            case .typing:
                if !found.isEmpty { target = found.firstIndex { $0.page >= startPage } ?? 0 }
            case .refresh:
                target = previous.flatMap { found.firstIndex(of: $0) }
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
            let page = view.flatMap { view in view.currentPage.flatMap { view.document?.index(for: $0) } } ?? 0
            let first = matches.firstIndex { $0.page >= page } ?? 0
            index = forward ? first : (first + matches.count - 1) % matches.count
        }
        select(index)
    }

    func replaceCurrent(_ matcher: TextMatcher, with replacement: String) {}
    func replaceAll(_ matcher: TextMatcher, with replacement: String) {}

    func endFind() {
        generation += 1
        matches = []
        selections = []
        current = nil
        view?.highlightedSelections = nil
    }

    func focusContent() {
        guard let view else { return }
        view.window?.makeFirstResponder(view.documentView ?? view)
    }

    /// The file changed on disk: its text is read again.
    func documentDidChange() {
        texts = nil
        guard isShowing, let matcher = session?.matcher else { return }
        search(matcher, mode: .refresh)
    }

    // MARK: Search

    nonisolated private static func pageTexts(url: URL) -> [String]? {
        guard let document = PDFDocument(url: url) else { return nil }
        return (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
    }

    nonisolated private static func find(_ matcher: TextMatcher, in pages: [String]) -> ([Match], Bool) {
        var found: [Match] = []
        for (page, text) in pages.enumerated() {
            for range in matcher.ranges(in: text, limit: TextMatcher.limit - found.count) {
                found.append(Match(page: page, range: range))
            }
            if found.count >= TextMatcher.limit { return (found, true) }
        }
        return (found, false)
    }

    private func apply(_ found: [Match], capped: Bool, current target: Int?) {
        self.capped = capped
        current = nil
        let document = view?.document
        // Only what PDFKit can select (and so tint).
        var kept: [Match] = [], selected: [PDFSelection] = []
        var keptTarget: Int?
        for (index, match) in found.enumerated() {
            guard let page = document?.page(at: match.page), let selection = page.selection(for: match.range) else { continue }
            if index == target { keptTarget = kept.count }
            kept.append(match)
            selected.append(selection)
        }
        matches = kept
        selections = selected
        if let target = keptTarget {
            select(target)
        } else {
            paint()
            report()
        }
    }

    private func select(_ index: Int) {
        guard selections.indices.contains(index), let view else { return }
        current = index
        paint()
        let selection = selections[index]
        view.setCurrentSelection(selection, animate: false)
        view.go(to: selection)
        report()
    }

    private func paint() {
        for (index, selection) in selections.enumerated() {
            selection.color = index == current ? FindColors.current : FindColors.match.withAlphaComponent(0.5)
        }
        view?.highlightedSelections = selections.isEmpty ? nil : selections
    }

    private func report() {
        session?.report(index: current.map { $0 + 1 } ?? 0, total: matches.count, capped: capped)
    }
}
