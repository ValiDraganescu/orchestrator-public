import AppKit
import OrchestratorShared

/// Find in the editor, as in VS Code: every match tinted, the current one
/// selected and outlined, the counter "3/12". Typing a query selects the
/// first match at or after where the caret was when the search began;
/// ↩ / ⇧↩ go from the selection. Editing the text while the bar is open
/// re-finds (150ms after typing pauses) without moving the caret.
/// Replace swaps the selected match and selects the next; Replace All is
/// one undo step. The search runs off the main actor; the tints are drawn
/// by `CodeTextView` for the visible matches only.
@MainActor
final class TextViewFinder: FindEngine {
    weak var textView: CodeTextView?
    weak var session: FindSession?

    /// Sorted, non-overlapping.
    private(set) var matches: [NSRange] = []
    private var capped = false
    private var matcher: TextMatcher?
    /// Where typing searches from: the caret when the search began, then
    /// each match stepped to.
    private var origin: Int?
    private var generation = 0
    private var refreshTask: Task<Void, Never>?

    init(textView: CodeTextView) {
        self.textView = textView
    }

    var isShowing: Bool {
        guard let session else { return false }
        return session.isActive(self)
    }

    // MARK: FindEngine

    var canReplace: Bool { textView?.isEditable ?? false }

    var selectionForFind: String? {
        guard let textView else { return nil }
        let range = textView.selectedRange()
        guard range.length > 0, range.length <= 1000 else { return nil }
        let text = (textView.string as NSString).substring(with: range)
        return text.contains(where: \.isNewline) ? nil : text
    }

    func search(_ matcher: TextMatcher?, mode: FindSearchMode) {
        guard let textView else { return }
        self.matcher = matcher
        if origin == nil { origin = textView.selectedRange().location }
        generation += 1
        refreshTask?.cancel()
        guard let matcher else {
            apply([], capped: false, select: nil)
            return
        }
        let text = textView.string
        let generation = generation
        let origin = origin ?? 0
        Task { @MainActor [weak self] in
            let found = await Task.detached(priority: .userInitiated) { matcher.ranges(in: text) }.value
            guard let self, self.generation == generation, self.textView?.string == text else { return }
            let target: Int? = mode == .typing && !found.isEmpty
                ? NSRange.firstIndex(in: found, atOrAfter: origin) % found.count
                : nil
            self.apply(found, capped: found.count >= TextMatcher.limit, select: target)
        }
    }

    func step(forward: Bool) {
        guard let textView, !matches.isEmpty else { return NSSound.beep() }
        let selection = textView.selectedRange()
        let index: Int
        if forward {
            let onMatch = currentIndex != nil
            index = NSRange.firstIndex(in: matches, atOrAfter: selection.location + (onMatch ? 1 : 0)) % matches.count
        } else {
            let before = NSRange.firstIndex(in: matches, atOrAfter: selection.location)
            index = before == 0 ? matches.count - 1 : before - 1
        }
        select(index, indicate: true)
    }

    func replaceCurrent(_ matcher: TextMatcher, with replacement: String) {
        guard let textView, let storage = textView.textStorage else { return }
        guard let index = currentIndex else { return step(forward: true) }
        let range = matches[index]
        let text = textView.string as NSString
        let value = matcher.replacement(forMatchAt: range, in: text, with: replacement)
        guard textView.shouldChangeText(in: range, replacementString: value) else { return NSSound.beep() }
        storage.replaceCharacters(in: range, with: NSAttributedString(string: value, attributes: textView.typingAttributes))
        textView.didChangeText()
        textView.undoManager?.setActionName("Replace")
        // Find again now, so the next match is the one to select.
        let after = range.location + (value as NSString).length
        let found = matcher.ranges(in: textView.string as NSString)
        self.matcher = matcher
        generation += 1
        refreshTask?.cancel()
        origin = after
        apply(found, capped: found.count >= TextMatcher.limit,
              select: found.isEmpty ? nil : NSRange.firstIndex(in: found, atOrAfter: after) % found.count)
    }

    func replaceAll(_ matcher: TextMatcher, with replacement: String) {
        guard let textView, let storage = textView.textStorage else { return }
        let old = textView.string
        let (new, count) = matcher.replacingAll(in: old, with: replacement)
        guard count > 0 else { return NSSound.beep() }
        let change = CodeEditor.Coordinator.changedRange(from: old as NSString, to: new as NSString)
        let value = (new as NSString).substring(with: change.new)
        guard textView.shouldChangeText(in: change.old, replacementString: value) else { return NSSound.beep() }
        storage.replaceCharacters(in: change.old, with: NSAttributedString(string: value, attributes: textView.typingAttributes))
        textView.didChangeText()
        textView.undoManager?.setActionName("Replace All")
        textView.setSelectedRange(NSRange(location: change.old.location, length: 0))
        search(matcher, mode: .refresh)
    }

    func endFind() {
        generation += 1
        refreshTask?.cancel()
        origin = nil
        matcher = nil
        guard !matches.isEmpty else { return }
        matches = []
        textView?.needsDisplay = true
    }

    func focusContent() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
    }

    // MARK: Text changes

    /// The text changed (typing, a reload): find again once it settles,
    /// leaving the caret alone.
    func textDidChange() {
        guard isShowing, let matcher else { return }
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard let self, !Task.isCancelled, self.isShowing else { return }
            self.search(matcher, mode: .refresh)
        }
    }

    /// The caret moved: the counter follows (the current match is the
    /// selected one).
    func selectionDidChange() {
        guard isShowing, !matches.isEmpty else { return }
        report()
        textView?.needsDisplay = true
    }

    // MARK: Matches

    /// The match the selection is, if any.
    var currentIndex: Int? {
        guard let textView, !matches.isEmpty else { return nil }
        let selection = textView.selectedRange()
        let index = NSRange.firstIndex(in: matches, atOrAfter: selection.location)
        return index < matches.count && matches[index] == selection ? index : nil
    }

    private func apply(_ found: [NSRange], capped: Bool, select target: Int?) {
        matches = found
        self.capped = capped
        textView?.needsDisplay = true
        if let target { select(target, indicate: false) } else { report() }
    }

    private func select(_ index: Int, indicate: Bool) {
        guard let textView, matches.indices.contains(index) else { return }
        let range = matches[index]
        origin = range.location
        textView.setSelectedRange(range)
        Self.center(range, in: textView)
        if indicate { textView.showFindIndicator(for: range) }
        report()
    }

    private func report() {
        session?.report(index: currentIndex.map { $0 + 1 } ?? 0, total: matches.count, capped: capped)
    }

    /// Scrolls `range` to the middle when it's off screen (or nearly).
    private static func center(_ range: NSRange, in textView: NSTextView) {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer,
              let clip = textView.enclosingScrollView?.contentView else { return }
        layoutManager.ensureLayout(forCharacterRange: range)
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
        rect = rect.offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
        let visible = clip.bounds.insetBy(dx: 0, dy: min(40, clip.bounds.height / 4))
        if !visible.contains(rect) {
            let y = max(0, rect.midY - clip.bounds.height / 2)
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            textView.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        // Sideways, for unwrapped long lines.
        textView.scrollRangeToVisible(range)
    }

    // MARK: Drawing (`CodeTextView`)

    /// The visible matches' rects, in the text view's coordinates.
    func rects(in dirty: NSRect) -> [(rect: NSRect, current: Bool)] {
        guard isShowing, !matches.isEmpty, let textView, let layoutManager = textView.layoutManager,
              let container = textView.textContainer else { return [] }
        let origin = textView.textContainerOrigin
        let local = dirty.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: local, in: container)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let current = currentIndex
        // A match can start a little before the first visible character.
        var index = max(0, NSRange.firstIndex(in: matches, atOrAfter: characters.location) - 1)
        var out: [(NSRect, Bool)] = []
        while index < matches.count, matches[index].location <= NSMaxRange(characters) {
            let range = matches[index]
            let matchGlyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layoutManager.enumerateEnclosingRects(
                forGlyphRange: matchGlyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container
            ) { rect, _ in
                out.append((rect.offsetBy(dx: origin.x, dy: origin.y), index == current))
            }
            index += 1
        }
        return out
    }
}
