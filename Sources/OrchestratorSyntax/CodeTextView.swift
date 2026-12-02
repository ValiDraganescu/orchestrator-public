import AppKit
import OrchestratorShared

/// The editor's text view: an `NSTextView` that also fills the caret's line
/// behind the text, across every row it wraps to, so a wrapped line reads as
/// one line, and tints the find bar's matches (`TextViewFinder`). ⌘-click
/// opens a web address, a file an import or a path names, or a name's
/// declarations and usages (`navigator`, also ⌘B / ⌥F7 at the caret).
@MainActor
final class CodeTextView: NSTextView, FindPaneView {
    /// With a session, ⌘F and Edit ▸ Find open the viewer's find bar
    /// instead of AppKit's.
    weak var findSession: FindSession?
    var findPane: FindSession.Pane { .text }
    var finder: TextViewFinder?
    /// Rainbow brackets and the caret's matching pair (`Brackets/`).
    var brackets: BracketHighlighter?
    /// Completion as you type (`Completion/`).
    private(set) lazy var completion: CompletionController = {
        let controller = CompletionController()
        controller.textView = self
        return controller
    }()
    /// Code navigation; off until the host gives it a context and a path.
    private(set) lazy var navigator: EditorNavigator = {
        let navigator = EditorNavigator()
        navigator.textView = self
        return navigator
    }()

    /// The caret's line rect in view coordinates (all its rows), or nil.
    func currentLineRect() -> NSRect? {
        guard let layoutManager, let container = textContainer else { return nil }
        let text = string as NSString
        let caret = min(selectedRange().location, text.length)
        let origin = textContainerOrigin
        if caret == text.length, text.length == 0 || text.character(at: text.length - 1) == 0x0A {
            // On the empty last line.
            let extra = layoutManager.extraLineFragmentRect
            return extra.isEmpty ? nil : NSRect(x: 0, y: extra.minY + origin.y, width: bounds.width, height: extra.height)
        }
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        let glyphs = layoutManager.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        var rect = NSRect.null
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, _, _ in
            rect = rect.union(fragment)
        }
        _ = container
        guard !rect.isNull else { return nil }
        return NSRect(x: 0, y: rect.minY + origin.y, width: bounds.width, height: rect.height)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        if let line = currentLineRect(), line.intersects(rect) {
            SyntaxTheme.currentLine.setFill()
            line.intersection(rect).fill()
        }
        // Under the text and the selection; the current match's outline
        // goes on top (`draw`), since the selection covers its fill.
        for match in finder?.rects(in: rect) ?? [] {
            (match.current ? FindColors.current : FindColors.match).setFill()
            NSBezierPath(roundedRect: match.rect, xRadius: 2, yRadius: 2).fill()
        }
        if let snippet = completion.snippet {
            let placeholders = snippet.placeholderRects
            for (ranges, current) in [(placeholders.others, false), (placeholders.current, true)] {
                for range in ranges {
                    for box in rects(for: range) where box.intersects(rect) {
                        (current ? FindColors.match : SyntaxTheme.selection).setFill()
                        NSBezierPath(roundedRect: box.insetBy(dx: -1, dy: 0), xRadius: 2, yRadius: 2).fill()
                        if current {
                            SyntaxTheme.cursor.withAlphaComponent(0.7).setStroke()
                            let outline = NSBezierPath(roundedRect: box.insetBy(dx: -0.5, dy: 0.5), xRadius: 2, yRadius: 2)
                            outline.lineWidth = 1
                            outline.stroke()
                        }
                    }
                }
            }
        }
        for bracket in matchedBracketRects() where bracket.intersects(rect) {
            BracketHighlighter.matchFill.setFill()
            NSBezierPath(roundedRect: bracket, xRadius: 2, yRadius: 2).fill()
            BracketHighlighter.matchOutline.setStroke()
            let outline = NSBezierPath(roundedRect: bracket.insetBy(dx: 0.5, dy: 0.5), xRadius: 2, yRadius: 2)
            outline.lineWidth = 1
            outline.stroke()
        }
    }

    /// A character range's boxes in view coordinates (one per line it
    /// spans; an empty range gets a caret-wide box).
    func rects(for range: NSRange) -> [NSRect] {
        guard let layoutManager, let container = textContainer, NSMaxRange(range) <= (string as NSString).length else { return [] }
        let origin = textContainerOrigin
        var boxes: [NSRect] = []
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        if range.length == 0 {
            let rect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphs.location, length: 0), in: container)
            return [NSRect(x: rect.minX + origin.x - 1, y: rect.minY + origin.y, width: 2, height: rect.height)]
        }
        layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
            boxes.append(rect.offsetBy(dx: origin.x, dy: origin.y))
        }
        return boxes
    }

    /// The caret's bracket and its partner, in view coordinates.
    func matchedBracketRects() -> [NSRect] {
        guard let pair = brackets?.matchedPair(), let layoutManager, let container = textContainer else { return [] }
        let origin = textContainerOrigin
        return [pair.0, pair.1].map { offset in
            let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: offset, length: 1), actualCharacterRange: nil)
            return layoutManager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for match in finder?.rects(in: dirtyRect) ?? [] where match.current {
            FindColors.currentOutline.setStroke()
            let path = NSBezierPath(roundedRect: match.rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 2, yRadius: 2)
            path.lineWidth = 1
            path.stroke()
        }
    }

    // MARK: Completion

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), completion.keyDown(event) { return }
        super.keyDown(with: event)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        completion.willInsert(text)
        super.insertText(string, replacementRange: replacementRange)
        if !hasMarkedText() { completion.didInsert(text) }
    }

    override func deleteBackward(_ sender: Any?) {
        super.deleteBackward(sender)
        completion.didDeleteBackward()
    }

    /// ⌥Esc and F5 (AppKit's completion keys) open ours.
    override func complete(_ sender: Any?) {
        completion.invoke()
    }

    override func resignFirstResponder() -> Bool {
        completion.close()
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            completion.close()
            completion.endSnippet()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    // MARK: Find menu

    override func performTextFinderAction(_ sender: Any?) {
        guard let findSession else { return super.performTextFinderAction(sender) }
        FindMenuAction.perform(sender, session: findSession, pane: findPane)
    }

    override func performFindPanelAction(_ sender: Any?) {
        guard let findSession else { return super.performFindPanelAction(sender) }
        FindMenuAction.perform(sender, session: findSession, pane: findPane)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if findSession != nil, item.action == #selector(performTextFinderAction(_:)) || item.action == #selector(performFindPanelAction(_:)) {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let before = currentLineRect()
        let bracketsBefore = matchedBracketRects()
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting { completion.selectionDidChange() }
        if let before { setNeedsDisplay(before) }
        if let after = currentLineRect() { setNeedsDisplay(after) }
        for rect in bracketsBefore + matchedBracketRects() { setNeedsDisplay(rect.insetBy(dx: -1, dy: -1)) }
    }

    // MARK: ⌘-click links and code navigation

    /// The link (or, with navigation on, the name or path) under the mouse
    /// while ⌘ is held: underlined, with the pointing hand. ⌘-click opens a
    /// link in the browser and navigates from anything else.
    private var hoveredLink: NSRange?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHoveredLink(at: event.locationInWindow, command: event.modifierFlags.contains(.command))
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let window else { return }
        updateHoveredLink(at: window.mouseLocationOutsideOfEventStream, command: event.modifierFlags.contains(.command))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setHoveredLink(nil)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.clickCount == 1 {
            if let link = link(at: event.locationInWindow) {
                NSWorkspace.shared.open(link.url)
                return
            }
            if navigator.isEnabled, let index = characterIndex(atWindowPoint: event.locationInWindow) {
                setHoveredLink(nil)
                navigator.navigate(at: index)
                return
            }
        }
        super.mouseDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Esc closes the completion list or ends a snippet before anything
        // else in the window takes it as a shortcut.
        // The list's keys (↩ ⇥ ↑ ↓ Esc…) and a snippet's (⇥ ⇧⇥ Esc) are the
        // editor's while they're up: a default button or a shortcut in the
        // window must not take them first.
        if window?.firstResponder === self, event.type == .keyDown, !hasMarkedText(),
           completion.isOpen || completion.snippet != nil, completion.keyDown(event) {
            return true
        }
        guard window?.firstResponder === self, navigator.isEnabled else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad])
        // ⌘B: Go to Declaration or Usages; ⌥F7: Find Usages; ⌥⌘← / ⌥⌘→ and
        // ⌘[ / ⌘]: Back / Forward (JetBrains keys).
        if (flags == .command && event.charactersIgnoringModifiers?.lowercased() == "b") || (flags == .option && event.keyCode == 98) {
            navigateAtCaret(nil)
            return true
        }
        if flags == [.command, .option], event.keyCode == 123 || event.keyCode == 124 {
            if event.keyCode == 123 { navigator.goBack() } else { navigator.goForward() }
            return true
        }
        if flags == .command, event.charactersIgnoringModifiers == "[" {
            navigator.goBack()
            return true
        }
        if flags == .command, event.charactersIgnoringModifiers == "]" {
            navigator.goForward()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// The mouse's back / forward buttons.
    override func otherMouseDown(with event: NSEvent) {
        guard navigator.isEnabled else { return super.otherMouseDown(with: event) }
        switch event.buttonNumber {
        case 3: navigator.goBack()
        case 4: navigator.goForward()
        default: super.otherMouseDown(with: event)
        }
    }

    @objc func navigateAtCaret(_ sender: Any?) {
        navigator.navigate(at: selectedRange().location)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        guard navigator.isEnabled, let menu else { return menu }
        // Right-clicking a name doesn't move the caret: navigate from the click.
        let index = characterIndex(atWindowPoint: event.locationInWindow)
        let item = NSMenuItem(title: "Go to Declaration or Usages", action: #selector(navigateFromMenu(_:)), keyEquivalent: "b")
        item.keyEquivalentModifierMask = .command
        item.target = self
        item.representedObject = index
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    @objc private func navigateFromMenu(_ sender: NSMenuItem) {
        navigator.navigate(at: (sender.representedObject as? Int) ?? selectedRange().location)
    }

    private func updateHoveredLink(at windowPoint: NSPoint, command: Bool) {
        guard command else { return setHoveredLink(nil) }
        if let link = link(at: windowPoint) {
            setHoveredLink(link.range)
        } else if navigator.isEnabled, let index = characterIndex(atWindowPoint: windowPoint) {
            setHoveredLink(CodeNavigator.hoverRange(at: index, in: string))
        } else {
            setHoveredLink(nil)
        }
        if hoveredLink != nil { NSCursor.pointingHand.set() }
    }

    private func setHoveredLink(_ range: NSRange?) {
        guard range != hoveredLink, let layoutManager else { return }
        if let old = hoveredLink, NSMaxRange(old) <= (string as NSString).length {
            layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: old)
        }
        hoveredLink = range
        if let range {
            layoutManager.addTemporaryAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, forCharacterRange: range)
        } else {
            NSCursor.iBeam.set()
        }
    }

    /// The character under a window point; nil past the end of a line's text.
    private func characterIndex(atWindowPoint windowPoint: NSPoint) -> Int? {
        guard let layoutManager, let container = textContainer else { return nil }
        let point = convert(windowPoint, from: nil)
        let inContainer = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let glyph = layoutManager.glyphIndex(for: inContainer, in: container, fractionOfDistanceThroughGlyph: &fraction)
        let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard glyphRect.insetBy(dx: -1, dy: 0).contains(inContainer) else { return nil }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        return index < (string as NSString).length ? index : nil
    }

    /// The link on the line under a window point, in the whole text's
    /// offsets.
    private func link(at windowPoint: NSPoint) -> LinkDetector.Link? {
        guard let index = characterIndex(atWindowPoint: windowPoint) else { return nil }
        let text = string as NSString
        let line = text.lineRange(for: NSRange(location: index, length: 0))
        guard line.length < 20_000 else { return nil }
        guard let found = LinkDetector.link(in: text.substring(with: line), at: index - line.location) else { return nil }
        return LinkDetector.Link(range: NSRange(location: found.range.location + line.location, length: found.range.length), url: found.url)
    }
}
