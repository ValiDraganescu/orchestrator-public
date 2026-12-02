import AppKit

/// An inserted snippet's tab stops in the editor: Tab and ⇧Tab move between
/// them (each selected), typing in one is mirrored into the stop's other
/// places (`${1:name} … $1`), and the session ends at `$0`, on Escape, or
/// when an edit lands outside the snippet. The stops follow every edit.
@MainActor
final class SnippetSession {
    private weak var textView: NSTextView?
    private var stops: [Snippet.Stop]
    private var current = 0
    private var mirroring = false
    private var observer: NSObjectProtocol?
    var onEnd: (() -> Void)?

    /// Starts on an inserted snippet: `base` is where its text begins.
    init?(snippet: Snippet, base: Int, textView: NSTextView) {
        guard snippet.hasPlaceholders else { return nil }
        self.textView = textView
        self.stops = snippet.stops.map { stop in
            var shifted = stop
            shifted.ranges = stop.ranges.map { NSRange(location: $0.location + base, length: $0.length) }
            return shifted
        }
        observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: textView.textStorage, queue: nil
        ) { [weak self] note in
            guard let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
            let edited = storage.editedRange
            let delta = storage.changeInLength
            MainActor.assumeIsolated { self?.textEdited(edited, delta: delta) }
        }
        select(0)
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// Every stop's places, the current one first, for drawing.
    var placeholderRects: (current: [NSRange], others: [NSRange]) {
        guard current < stops.count else { return ([], []) }
        let others = stops.enumerated().filter { $0.offset != current && $0.element.index != 0 }.flatMap(\.element.ranges)
        return (stops[current].ranges, others)
    }

    func next() { move(by: 1) }
    func previous() { move(by: -1) }

    func end() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        stops.removeAll()
        textView?.needsDisplay = true
        let done = onEnd
        onEnd = nil
        done?()
    }

    private func move(by delta: Int) {
        let target = current + delta
        guard target >= 0 else { return }
        guard target < stops.count else { return end() }
        select(target)
        if stops[target].index == 0 { end() }
    }

    private func select(_ index: Int) {
        guard let textView, index < stops.count, let first = stops[index].ranges.first else { return }
        current = index
        textView.setSelectedRange(first)
        textView.scrollRangeToVisible(first)
        textView.needsDisplay = true
    }

    /// Moves the stops with an edit; types it into the mirrors; ends the
    /// session when the edit is outside the snippet.
    private func textEdited(_ edited: NSRange, delta: Int) {
        guard !stops.isEmpty else { return }
        let oldStart = edited.location
        let oldEnd = NSMaxRange(edited) - delta
        var inside: (stop: Int, range: Int)?
        for (s, stop) in stops.enumerated() {
            for (r, range) in stop.ranges.enumerated() where oldStart >= range.location && oldEnd <= NSMaxRange(range) {
                if inside == nil || s == current { inside = (s, r) }
            }
        }
        guard let inside else {
            if !mirroring { end() }
            return
        }
        for s in stops.indices {
            for r in stops[s].ranges.indices {
                var range = stops[s].ranges[r]
                if s == inside.stop && r == inside.range {
                    range.length = max(0, range.length + delta)
                } else if range.location >= oldEnd {
                    // After the edit, or an empty stop right where the
                    // edited one ends (`${1:n}$0`): it moves along.
                    range.location += delta
                } else if range.location < oldStart, NSMaxRange(range) >= oldEnd, s != inside.stop {
                    // A stop that contains the edited one (nested).
                    range.length = max(0, range.length + delta)
                }
                stops[s].ranges[r] = range
            }
        }
        textView?.needsDisplay = true
        guard !mirroring, stops[inside.stop].ranges.count > 1 else { return }
        let stopIndex = inside.stop
        let source = inside.range
        // After this edit finishes: copy the edited place into its mirrors.
        DispatchQueue.main.async { [weak self] in self?.mirror(stop: stopIndex, from: source) }
    }

    private func mirror(stop: Int, from source: Int) {
        guard let textView, let storage = textView.textStorage, stop < stops.count, source < stops[stop].ranges.count else { return }
        let sourceRange = stops[stop].ranges[source]
        guard NSMaxRange(sourceRange) <= storage.length else { return }
        let value = (storage.string as NSString).substring(with: sourceRange)
        mirroring = true
        defer { mirroring = false }
        let selection = textView.selectedRange()
        // Back to front, so earlier places keep their offsets while editing.
        let targets = stops[stop].ranges.indices.filter { $0 != source }.sorted { stops[stop].ranges[$0].location > stops[stop].ranges[$1].location }
        var caret = selection
        for r in targets {
            let range = stops[stop].ranges[r]
            guard NSMaxRange(range) <= storage.length, (storage.string as NSString).substring(with: range) != value else { continue }
            guard textView.shouldChangeText(in: range, replacementString: value) else { continue }
            storage.replaceCharacters(in: range, with: value)
            textView.didChangeText()
            if range.location < caret.location { caret.location += (value as NSString).length - range.length }
        }
        textView.setSelectedRange(caret)
    }
}
