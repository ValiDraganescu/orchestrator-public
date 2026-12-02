import AppKit
import SwiftTerm

/// ⌘F in a terminal: searches its scrollback and shows `TerminalFindBar`
/// at its top-right corner. The bar is a subview of the terminal view, so
/// it, its query and its options belong to that terminal and survive
/// switching away and back.
///
/// Two engines, one result:
/// - **Counting** ("12/40") scans a text snapshot of the buffer on a
///   background queue (`TerminalTextSnapshot`). It runs first on every
///   query change, so a query with no matches never walks the buffer on
///   main.
/// - **Stepping** uses SwiftTerm's search (`findPrevious` / `findNext`),
///   the only way to select a match and scroll to it.
///
/// Matches start from the newest output (the bottom) and step up: ↩ / ↑ /
/// ⌘G go older, ⇧↩ / ↓ / ⇧⌘G newer. The current match is the terminal's
/// selection, so ⌘C copies it. Output arriving while the bar is open
/// re-counts once it settles.
extension TerminalHostView {
    /// Past this the counter shows "N+".
    static let findCountLimit = 2000

    public var isFindBarOpen: Bool { findBar?.isHidden == false }

    /// Opens the bar, or focuses it again. A single-line selection the
    /// user made becomes the query (not the match a previous find selected).
    public func showFindBar() {
        let bar = findBar ?? makeFindBar()
        let wasHidden = bar.isHidden
        bar.isHidden = false
        suspendDiffFolding(true)
        if let selected = getSelection(), !selected.isEmpty, !selected.contains("\n"),
           selected.count <= 200, selected != lastFindMatchText {
            bar.query = selected
        }
        bar.focus()
        if wasHidden || !bar.query.isEmpty {
            restartFind()
        }
    }

    public func closeFindBar() {
        guard let bar = findBar, !bar.isHidden else { return }
        findCountWork?.cancel()
        findCountGeneration += 1
        findMatches = nil
        bar.isHidden = true
        clearSearch()
        lastFindMatchText = nil
        suspendDiffFolding(false)
        window?.makeFirstResponder(self)
    }

    /// Up the scrollback.
    public func findOlder() { stepFind(older: true) }
    /// Down toward the newest output.
    public func findNewer() { stepFind(older: false) }

    private var findOptions: SearchOptions {
        SearchOptions(caseSensitive: findBar?.caseSensitive ?? false, regex: findBar?.regex ?? false)
    }

    private func makeFindBar() -> TerminalFindBar {
        let bar = TerminalFindBar()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.isHidden = true
        bar.onQueryChange = { [weak self] _ in self?.restartFind() }
        bar.onOptionsChange = { [weak self] in self?.restartFind(optionsChanged: true) }
        bar.onOlder = { [weak self] in self?.findOlder() }
        bar.onNewer = { [weak self] in self?.findNewer() }
        bar.onClose = { [weak self] in self?.closeFindBar() }
        addSubview(bar)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            // Clear of SwiftTerm's scroller.
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            bar.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            bar.widthAnchor.constraint(equalToConstant: 400).withPriority(.defaultHigh),
        ])
        findBar = bar
        return bar
    }

    /// The query or options changed: count first, then step from the
    /// current match toward older output, so a longer query keeps its
    /// place and a fresh one lands on the newest match.
    private func restartFind(optionsChanged: Bool = false) {
        guard let bar = findBar else { return }
        findCountWork?.cancel()
        findMatches = nil
        guard !bar.query.isEmpty else {
            findCountGeneration += 1
            clearSearch()
            lastFindMatchText = nil
            bar.showCount(index: 0, total: 0, capped: false)
            findSettled?()
            return
        }
        // Step from the previous match, or from what the user selected
        // when it is the query; any other selection isn't a place to start.
        if let selected = getSelection(), selected != lastFindMatchText,
           selected.caseInsensitiveCompare(bar.query) != .orderedSame {
            selectNone()
        }
        countMatches { [weak self] matches in
            guard let self else { return }
            if matches.isEmpty {
                self.selectNone()
                self.lastFindMatchText = nil
            } else if optionsChanged, self.lastFindMatchText != nil {
                // Same query: SwiftTerm would step past the current match.
                // Out and back lands on it again, or on the nearest match
                // before it when the new options exclude it.
                self.step(older: false)
                self.step(older: true)
            } else {
                self.step(older: true)
            }
        }
    }

    private func stepFind(older: Bool) {
        guard let bar = findBar, !bar.isHidden, !bar.query.isEmpty, findMatches?.isEmpty != true else { return }
        step(older: older)
        if findMatches == nil { countMatches() }
    }

    private func step(older: Bool) {
        guard let bar = findBar else { return }
        let found = older ? findPrevious(bar.query, options: findOptions) : findNext(bar.query, options: findOptions)
        lastFindMatchText = found ? getSelection() : nil
        showFindPosition()
    }

    /// Counts the query's matches off the main actor and shows where the
    /// current one sits. Only capturing the snapshot runs on main, once per
    /// output burst. `then` runs with the matches unless a newer count or
    /// edit overtook this one.
    private func countMatches(then: (([Position]) -> Void)? = nil) {
        guard let bar = findBar, !bar.query.isEmpty else { return }
        let terminal = getTerminal()
        if findSnapshot?.cols != terminal.cols { findSnapshot = nil }
        let snapshot = findSnapshot ?? TerminalTextSnapshot.capture(terminal)
        findSnapshot = snapshot
        findCountGeneration += 1
        let generation = findCountGeneration
        let (query, caseSensitive, regex) = (bar.query, bar.caseSensitive, bar.regex)
        let limit = Self.findCountLimit
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let matches = snapshot.matches(of: query, caseSensitive: caseSensitive, regex: regex, limit: limit)
            DispatchQueue.main.async {
                guard let self, generation == self.findCountGeneration, let bar = self.findBar else { return }
                guard let matches else {
                    self.clearSearch()
                    bar.showInvalidPattern()
                    self.findSettled?()
                    return
                }
                self.findMatches = matches
                then?(matches)
                self.showFindPosition()
            }
        }
    }

    private func showFindPosition() {
        guard let bar = findBar, let matches = findMatches else { return }
        let index = TerminalTextSnapshot.index(of: findSelectionStart, in: matches)
        bar.showCount(index: index, total: matches.count, capped: matches.count >= Self.findCountLimit)
        findSettled?()
    }

    /// Every PTY burst: the snapshot is stale. While the bar is open,
    /// re-count once output settles; the current match keeps its
    /// selection, so stepping continues from it.
    func findOutputArrived() {
        findSnapshot = nil
        guard isFindBarOpen, findBar?.query.isEmpty == false else { return }
        findMatches = nil
        findCountWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.countMatches() }
        findCountWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: work)
    }

    /// Start of the current selection, in buffer rows. SwiftTerm keeps its
    /// `selection` (and its type) internal; read the stored `start` / `end`
    /// by reflection. Nil if that ever moves: the counter then shows
    /// "N matches" without a position.
    var findSelectionStart: Position? {
        guard selectionActive else { return nil }
        var mirror: Mirror? = Mirror(reflecting: self)
        while let m = mirror {
            if let service = m.children.first(where: { $0.label == "selection" })?.value {
                let fields = Mirror(reflecting: Self.unwrap(service)).children
                guard let a = fields.first(where: { $0.label == "start" })?.value as? Position,
                      let b = fields.first(where: { $0.label == "end" })?.value as? Position else { return nil }
                let aFirst = a.row < b.row || (a.row == b.row && a.col <= b.col)
                return aFirst ? a : b
            }
            mirror = m.superclassMirror
        }
        return nil
    }

    /// `selection` is an implicitly unwrapped optional: reflect its payload.
    private static func unwrap(_ value: Any) -> Any {
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional, let some = mirror.children.first else { return value }
        return some.value
    }

    /// Edit ▸ Find menu items (`performFindPanelAction` / `performTextFinderAction`
    /// in `TerminalHostView`) land here instead of SwiftTerm's own bar.
    func handleFindMenu(_ action: NSTextFinder.Action?) {
        switch action {
        case .nextMatch: isFindBarOpen ? findOlder() : showFindBar()
        case .previousMatch: isFindBarOpen ? findNewer() : showFindBar()
        case .hideFindInterface: closeFindBar()
        default: showFindBar()
        }
    }

    /// ⌘F, and ⌘G / ⇧⌘G while a search is open. Called from
    /// `performKeyEquivalent` while the terminal has focus.
    func handleFindKey(_ key: String, flags: NSEvent.ModifierFlags) -> Bool {
        switch (key, flags) {
        case ("f", [.command]):
            showFindBar()
        case ("g", [.command]) where isFindBarOpen:
            findOlder()
        case ("g", [.command, .shift]) where isFindBarOpen:
            findNewer()
        default:
            return false
        }
        return true
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
