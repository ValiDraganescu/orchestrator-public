import AppKit

/// Completion in one editor, VS Code's behaviour on a native list:
///
/// - It opens by itself on a word being typed (not in a comment or a
///   string), on a source's trigger character (`.`, and the server's: `"`,
///   `/`, `@`, `<`…), and on ⌃Space or ⌥Esc.
/// - Typing filters it fuzzily (`FuzzyScore`); an answer marked incomplete
///   is asked again as you type. ↑ ↓ ⇞ ⇟ move, ↩ inserts, ⇥ replaces the
///   word under the caret, Esc closes, ⌃Space shows or hides the details.
///   A suggestion's commit character (`(` after a function) accepts it and
///   is typed after it.
/// - Accepting applies the item's text (a snippet's tab stops follow,
///   `SnippetSession`) and its other edits (auto-imports) as one undo step,
///   waiting briefly for the server's resolve when the edits come from it.
/// - What was picked for a prefix is preselected the next time that prefix
///   is typed.
@MainActor
final class CompletionController {
    weak var textView: CodeTextView?
    /// The worktree's intelligence, or the document-words fallback.
    var intelligence: EditorIntelligence?
    var path: String?
    var language: SyntaxLanguage? {
        didSet { bracketSyntax = BracketSyntax(language) }
    }
    private var bracketSyntax: BracketSyntax?

    /// Made on first use: an editor that never completes makes no windows.
    private var listWindow: CompletionListWindow?
    private var detailsWindow: CompletionDetailsWindow?
    private var list: CompletionListWindow {
        if let listWindow { return listWindow }
        let made = CompletionListWindow()
        made.onAccept = { [weak self] row in self?.accept(row: row, replacing: false) }
        made.onSelect = { [weak self] row in self?.selectionMoved(to: row) }
        listWindow = made
        return made
    }
    private var details: CompletionDetailsWindow {
        if let detailsWindow { return detailsWindow }
        let made = CompletionDetailsWindow()
        detailsWindow = made
        return made
    }
    private var showsDetails = true

    private struct Session {
        /// Start of the word being completed when the answer was asked for.
        var anchor: Int
        /// The caret when it was asked for.
        var requestOffset: Int
        var items: [CodeCompletion]
        var isIncomplete: Bool
        var status: String?
        /// ⌃Space: show the status even without suggestions.
        var explicit: Bool
        var rows: [CompletionListWindow.Row] = []
    }

    private var session: Session?
    private var requestTask: Task<Void, Never>?
    private var resolveTask: Task<Void, Never>?
    private var generation = 0
    private var resolved: [Int: CodeCompletion] = [:]
    private var accepting = false
    private(set) var snippet: SnippetSession?
    private var scrollObserver: NSObjectProtocol?
    /// While the list or a snippet is up, its keys are taken before the
    /// window dispatches them: a default button or a shortcut elsewhere in
    /// the window (a hidden tab's) would otherwise get ↩ first.
    private var keyMonitor: Any?

    /// Prefix (lower-cased) → label picked last time, app-wide.
    private static var recent: [String: String] = [:]

    var isOpen: Bool { session != nil && (listWindow?.isVisible ?? false) }

    // MARK: Hooks from the text view

    /// Before the text view handles a key: true = handled here.
    func keyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad, .capsLock])
        let controlSpace = flags == .control && event.keyCode == 49
        if isOpen {
            switch (event.keyCode, flags) {
            case (125, []): list.move(by: 1); return true
            case (126, []): list.move(by: -1); return true
            case (45, .control): list.move(by: 1); return true    // ⌃N
            case (35, .control): list.move(by: -1); return true   // ⌃P
            case (121, []): list.move(by: CompletionListWindow.visibleRows - 1); return true
            case (116, []): list.move(by: -(CompletionListWindow.visibleRows - 1)); return true
            case (36, []), (76, []):
                accept(row: list.selectedIndex, replacing: false); return true
            case (48, []):
                accept(row: list.selectedIndex, replacing: true); return true
            case (53, _):
                close(); return true
            default:
                if controlSpace {
                    showsDetails.toggle()
                    if showsDetails { selectionMoved(to: list.selectedIndex) } else { details.dismiss() }
                    return true
                }
                return false
            }
        }
        if controlSpace {
            invoke()
            return true
        }
        if let snippet {
            switch (event.keyCode, flags) {
            case (48, []): snippet.next(); return true
            case (48, .shift): snippet.previous(); return true
            case (53, _): snippet.end(); return true
            default: break
            }
        }
        return false
    }

    /// ⌃Space / ⌥Esc (`complete:`).
    func invoke() {
        guard let textView, textView.isEditable else { return }
        request(.invoked, explicit: true, caret: textView.selectedRange().location)
    }

    /// Before typed text goes in: a commit character accepts the selection
    /// first (the character is then typed after it).
    func willInsert(_ text: String) {
        guard isOpen, let session, (text as NSString).length == 1, let row = selectedRow(),
              row.item.commitCharacters.contains(text), let textView else { return }
        let caret = textView.selectedRange().location
        guard caret > session.anchor else { return }
        accept(row: list.selectedIndex, replacing: false, immediately: true)
    }

    /// After typed text went in.
    func didInsert(_ text: String) {
        guard !accepting, let textView, textView.isEditable else { return }
        let caret = textView.selectedRange().location
        guard (text as NSString).length == 1, textView.selectedRange().length == 0 else { return close() }
        let c = (text as NSString).character(at: 0)
        let hyphen = language?.completesHyphenatedWords ?? false
        let triggers = path.map { intelligence?.triggerCharacters(path: $0) ?? [] } ?? []
        if WordCounts.isWordCharacter(c, hyphen: hyphen) {
            // A word that starts with a digit is a number: nothing to complete.
            let start = wordStart(at: caret)
            if start < caret, case let first = (textView.string as NSString).character(at: start), first >= 0x30 && first <= 0x39 {
                return isOpen ? close() : ()
            }
            if isOpen || requestTask != nil, let session {
                refilter()
                if session.isIncomplete { request(.incomplete, explicit: session.explicit, caret: caret, delay: 30) }
                return
            }
            guard language?.completesWhileTyping ?? false, !lexicalContext(at: caret).comment, !lexicalContext(at: caret).string else { return }
            request(.invoked, explicit: false, caret: caret)
            return
        }
        if triggers.contains(text) {
            let context = lexicalContext(at: caret)
            // `.` in prose or a string is not a member access; other
            // trigger characters (`"`, `/`) complete import paths in strings.
            if context.comment || (context.string && text == ".") { return close() }
            request(.character(text), explicit: false, caret: caret)
            return
        }
        close()
    }

    func didDeleteBackward() {
        guard let session, let textView else { return }
        let caret = textView.selectedRange().location
        // Deleting back past where the word started closes the list.
        if caret < session.anchor { return close() }
        refilter()
        if session.isIncomplete { request(.incomplete, explicit: session.explicit, caret: caret, delay: 30) }
    }

    func selectionDidChange() {
        guard !accepting, let session, let textView else { return }
        let selection = textView.selectedRange()
        guard selection.length == 0, selection.location >= session.anchor else { return close() }
        let text = textView.string as NSString
        let hyphen = language?.completesHyphenatedWords ?? false
        for i in session.anchor..<min(selection.location, text.length) where !WordCounts.isWordCharacter(text.character(at: i), hyphen: hyphen) {
            return close()
        }
    }

    func close() {
        generation += 1
        requestTask?.cancel()
        requestTask = nil
        resolveTask?.cancel()
        session = nil
        resolved.removeAll()
        listWindow?.dismiss()
        detailsWindow?.dismiss()
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        scrollObserver = nil
        updateKeyMonitor()
    }

    func endSnippet() {
        snippet?.end()
        snippet = nil
        updateKeyMonitor()
    }

    private func updateKeyMonitor() {
        let needed = isOpen || snippet != nil
        if needed, keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] incoming in
                // Local monitors run on the main thread.
                nonisolated(unsafe) let event = incoming
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let textView = self.textView, let window = textView.window,
                          event.window === window, window.firstResponder === textView, !textView.hasMarkedText() else { return false }
                    return self.keyDown(event)
                }
                return handled ? nil : incoming
            }
        } else if !needed, let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    // MARK: Asking

    private func wordStart(at caret: Int) -> Int {
        guard let textView else { return caret }
        let text = textView.string as NSString
        let hyphen = language?.completesHyphenatedWords ?? false
        var start = min(caret, text.length)
        while start > 0, WordCounts.isWordCharacter(text.character(at: start - 1), hyphen: hyphen) { start -= 1 }
        return start
    }

    private func lexicalContext(at caret: Int) -> (comment: Bool, string: Bool) {
        guard let bracketSyntax, let textView else { return (false, false) }
        let text = textView.string as NSString
        let lineStart = text.lineRange(for: NSRange(location: min(caret, text.length), length: 0)).location
        let length = min(caret, text.length) - lineStart
        guard length > 0, length < 4000 else { return (false, false) }
        var buffer = [unichar](repeating: 0, count: length)
        text.getCharacters(&buffer, range: NSRange(location: lineStart, length: length))
        return bracketSyntax.lineEndContext(buffer)
    }

    private func request(_ trigger: CompletionTrigger, explicit: Bool, caret: Int, delay: UInt64 = 0) {
        guard let intelligence, let path else { return }
        generation += 1
        let current = generation
        requestTask?.cancel()
        let anchor = wordStart(at: caret)
        requestTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay * 1_000_000) }
            defer { self?.updateKeyMonitor() }
            guard !Task.isCancelled, let self, let textView = self.textView else { return }
            let offset = textView.selectedRange().location
            let answer = await intelligence.complete(path: path, offset: offset, trigger: trigger)
            guard !Task.isCancelled, current == self.generation, let textView = self.textView else { return }
            let now = textView.selectedRange()
            guard now.length == 0, now.location >= anchor else { return self.close() }
            self.requestTask = nil
            let previous = self.session
            self.session = Session(anchor: previous?.anchor ?? anchor, requestOffset: offset, items: answer.items,
                                   isIncomplete: answer.isIncomplete, status: answer.status,
                                   explicit: explicit || (previous?.explicit ?? false))
            if previous == nil || trigger != .incomplete { self.session?.anchor = anchor }
            self.refilter()
        }
    }

    // MARK: Filtering

    private func refilter() {
        guard var session, let textView, let window = textView.window else { return }
        let text = textView.string as NSString
        let caret = textView.selectedRange().location
        guard caret >= session.anchor, caret <= text.length else { return close() }
        let lineStart = text.lineRange(for: NSRange(location: caret, length: 0)).location
        var patterns: [Int: [unichar]] = [:]
        func pattern(from start: Int) -> [unichar] {
            if let hit = patterns[start] { return hit }
            let range = NSRange(location: start, length: caret - start)
            var chars = [unichar](repeating: 0, count: range.length)
            if range.length > 0 { text.getCharacters(&chars, range: range) }
            patterns[start] = chars
            return chars
        }
        var scored: [(row: CompletionListWindow.Row, score: Int, index: Int)] = []
        var anyPattern = false
        for (index, item) in session.items.enumerated() {
            var start = session.anchor
            if let range = item.insertRange, range.location <= caret, range.location >= lineStart { start = range.location }
            let typed = pattern(from: start)
            if !typed.isEmpty { anyPattern = true }
            guard let match = FuzzyScore.match(typed, Array(item.filterText.utf16)) else { continue }
            // Emphasis goes on the label: map when the filter text is the label.
            let matches = item.filterText == item.label ? match.positions : Self.positions(of: typed, in: item.label)
            scored.append((CompletionListWindow.Row(item: item, matches: matches), match.score, index))
        }
        if anyPattern {
            scored.sort { a, b in
                if a.score != b.score { return a.score > b.score }
                if a.row.item.sortText != b.row.item.sortText { return a.row.item.sortText < b.row.item.sortText }
                return a.row.item.label.count < b.row.item.label.count
            }
        } else {
            scored.sort { a, b in
                if a.row.item.sortText != b.row.item.sortText { return a.row.item.sortText < b.row.item.sortText }
                return a.index < b.index
            }
        }
        let rows = scored.prefix(400).map(\.row)
        session.rows = Array(rows)
        self.session = session
        let typedPrefix = String(utf16CodeUnits: pattern(from: session.anchor), count: pattern(from: session.anchor).count)
        guard !rows.isEmpty || (session.explicit && session.status != nil) else {
            if session.isIncomplete && !session.explicit {
                list.dismiss()
                details.dismiss()
                updateKeyMonitor()
                return
            }
            return close()
        }
        var selected = 0
        if let recent = Self.recent[typedPrefix.lowercased()], let index = rows.prefix(30).firstIndex(where: { $0.item.label == recent }) {
            selected = index
        } else if typedPrefix.isEmpty, let index = rows.prefix(50).firstIndex(where: { $0.item.preselect }) {
            selected = index
        }
        let anchorRect = textView.firstRect(forCharacterRange: NSRange(location: session.anchor, length: 0), actualRange: nil)
        let font = textView.font ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        list.show(Array(rows), selected: selected, status: session.status, font: font, anchor: anchorRect, parent: window)
        observeScrolling()
        updateKeyMonitor()
    }

    /// Where the typed characters fall in a label (in order, any case).
    private static func positions(of typed: [unichar], in label: String) -> [Int] {
        let chars = Array(label.utf16)
        var out: [Int] = []
        var j = 0
        for c in typed {
            while j < chars.count, FuzzyScore.lower(chars[j]) != FuzzyScore.lower(c) { j += 1 }
            guard j < chars.count else { return [] }
            out.append(j)
            j += 1
        }
        return out
    }

    private func observeScrolling() {
        guard scrollObserver == nil, let clip = textView?.enclosingScrollView?.contentView else { return }
        scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition() }
        }
    }

    private func reposition() {
        guard isOpen, let session, let textView, let window = textView.window else { return }
        let anchorRect = textView.firstRect(forCharacterRange: NSRange(location: session.anchor, length: 0), actualRange: nil)
        let visible = window.convertToScreen(textView.convert(textView.visibleRect, to: nil))
        guard visible.intersects(anchorRect.insetBy(dx: -1, dy: -1)) else { return close() }
        let font = textView.font ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        list.show(session.rows, selected: max(list.selectedIndex, 0), status: session.status, font: font, anchor: anchorRect, parent: window)
    }

    // MARK: Details

    private func selectedRow() -> CompletionListWindow.Row? {
        let index = list.selectedIndex
        guard let session, index >= 0, index < session.rows.count else { return nil }
        return session.rows[index]
    }

    private func selectionMoved(to row: Int) {
        guard let session, row >= 0, row < session.rows.count, let textView, let window = textView.window else { return }
        let item = resolved[session.rows[row].item.id] ?? session.rows[row].item
        let font = textView.font ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        if showsDetails {
            details.show(item, language: language, font: font, beside: list.listFrame, parent: window)
        }
        guard item.needsResolve, resolved[item.id] == nil, let intelligence, let path else { return }
        resolveTask?.cancel()
        resolveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            let full = await intelligence.resolve(item, path: path)
            guard !Task.isCancelled, let self else { return }
            self.resolved[item.id] = full
            if let current = self.selectedRow(), current.item.id == item.id, self.showsDetails,
               let textView = self.textView, let window = textView.window {
                self.details.show(full, language: self.language, font: font, beside: self.list.listFrame, parent: window)
            }
        }
    }

    // MARK: Accepting

    /// `immediately`: a commit character is being typed right after, so
    /// the item goes in now with what it has (its resolve can't be waited
    /// for: the character would land first).
    private func accept(row index: Int, replacing: Bool, immediately: Bool = false) {
        guard let session, index >= 0, index < session.rows.count, let textView else { return close() }
        let item = resolved[session.rows[index].item.id] ?? session.rows[index].item
        let typedPrefix = currentPrefix(session)
        // The edit ends where the caret was on accepting: what is typed
        // while the resolve is in flight goes after it and stays.
        let caret = textView.selectedRange().location
        close()
        if item.needsResolve, !immediately, let intelligence, let path {
            // Auto-imports and call snippets come with the resolved item.
            accepting = true
            Task { [weak self] in
                let full = (try? await Self.timeout(1.0) { await intelligence.resolve(item, path: path) }) ?? item
                guard let self else { return }
                self.accepting = false
                self.apply(full, session: session, replacing: replacing, typedPrefix: typedPrefix, caret: caret)
            }
            return
        }
        apply(item, session: session, replacing: replacing, typedPrefix: typedPrefix, caret: caret)
    }

    private func currentPrefix(_ session: Session) -> String {
        guard let textView else { return "" }
        let caret = textView.selectedRange().location
        let text = textView.string as NSString
        guard caret >= session.anchor, caret <= text.length else { return "" }
        return text.substring(with: NSRange(location: session.anchor, length: caret - session.anchor))
    }

    private static func timeout<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); return nil }
            defer { group.cancelAll() }
            while let value = try await group.next() {
                if let value { return value }
                throw CancellationError()
            }
            throw CancellationError()
        }
    }

    private func apply(_ item: CodeCompletion, session: Session, replacing: Bool, typedPrefix: String, caret acceptedAt: Int) {
        guard let textView, let storage = textView.textStorage else { return }
        accepting = true
        defer { accepting = false }
        let text = storage.string as NSString
        let caret = min(acceptedAt, text.length)
        // Typed while the resolve was in flight: the caret is past it.
        let liveCaret = textView.selectedRange().location
        let typedMeanwhile = liveCaret != caret
        let typedSince = caret - session.requestOffset
        var start = session.anchor
        if let range = item.insertRange, range.location <= caret { start = range.location }
        start = min(start, caret)
        var end = caret
        let hyphen = language?.completesHyphenatedWords ?? false
        if replacing {
            if let range = item.replaceRange {
                end = max(caret, NSMaxRange(range) + typedSince)
            } else {
                while end < text.length, WordCounts.isWordCharacter(text.character(at: end), hyphen: hyphen) { end += 1 }
            }
        } else if let range = item.insertRange, NSMaxRange(range) + typedSince > caret {
            end = NSMaxRange(range) + typedSince
        }
        end = min(max(end, caret), text.length)

        // A snippet's placeholders would land before what was typed
        // meanwhile (`fn(n)(`): then just the name goes in.
        let snippet: Snippet? = item.isSnippet && !typedMeanwhile
            ? Snippet.parse(item.insertText, variables: Snippet.variables(path: path))
            : nil
        let insertion = snippet?.text ?? (item.isSnippet ? item.label : item.insertText)
        let main = CodeTextEdit(range: NSRange(location: start, length: end - start), text: insertion)
        let others = item.additionalEdits.compactMap { edit -> CodeTextEdit? in
            var range = edit.range
            if range.location >= session.requestOffset { range.location += typedSince }
            guard NSMaxRange(range) <= start || range.location >= end, NSMaxRange(range) <= text.length else { return nil }
            return CodeTextEdit(range: range, text: edit.text)
        }
        let edits = ([main] + others).sorted { $0.range.location > $1.range.location }
        let undo = textView.undoManager
        // One undo step of its own: not merged with the typing before it.
        textView.breakUndoCoalescing()
        undo?.beginUndoGrouping()
        for edit in edits where textView.shouldChangeText(in: edit.range, replacementString: edit.text) {
            storage.replaceCharacters(in: edit.range, with: NSAttributedString(string: edit.text, attributes: textView.typingAttributes))
            textView.didChangeText()
        }
        undo?.endUndoGrouping()
        undo?.setActionName("Completion")
        textView.breakUndoCoalescing()

        let shift = others.filter { $0.range.location < start }.reduce(0) { $0 + ($1.text as NSString).length - $1.range.length }
        let base = start + shift
        if !typedPrefix.isEmpty { Self.recent[typedPrefix.lowercased()] = item.label }
        if typedMeanwhile {
            // Every edit was before the live caret: it moves by all of them.
            let total = edits.reduce(0) { $0 + ($1.text as NSString).length - $1.range.length }
            textView.setSelectedRange(NSRange(location: min(liveCaret + total, storage.length), length: 0))
        } else if let snippet, let session = SnippetSession(snippet: snippet, base: base, textView: textView) {
            session.onEnd = { [weak self] in
                self?.snippet = nil
                self?.updateKeyMonitor()
            }
            self.snippet?.end()
            self.snippet = session
            updateKeyMonitor()
        } else if let snippet, let final = snippet.stops.last?.ranges.first {
            textView.setSelectedRange(NSRange(location: base + final.location, length: 0))
        } else {
            textView.setSelectedRange(NSRange(location: base + (insertion as NSString).length, length: 0))
        }
        textView.scrollRangeToVisible(textView.selectedRange())
    }
}

