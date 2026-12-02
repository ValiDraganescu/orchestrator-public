import AppKit
import Neon
import SwiftTreeSitter
import SwiftUI

/// An editable, syntax-highlighted code view: a TextKit 1 `NSTextView`
/// with a line-number gutter, highlighted by Neon over tree-sitter.
/// Neon parses incrementally and styles only what's on screen, so typing
/// and scrolling stay instant up to the viewer's 2 MB cap.
///
/// `text` flows out on every edit. It flows *in* only when
/// `documentVersion` changes (a different file loaded: caret to the top)
/// or `reloadVersion` changes (the same file re-read from disk: caret and
/// scroll stay), so a keystroke's round trip through the binding never
/// resets the view.
///
/// `wrapsLines` soft-wraps at the view's width: continuation rows hang at
/// their line's indentation (`SoftWrap`), the gutter marks them ↪, and the
/// caret's line is banded across all its rows. `onTopLineChange` reports
/// the line at the top of the view as it scrolls (1-based, with the
/// fraction scrolled into it), for a preview that follows. `edit` replaces
/// the text as one undoable change (Format). `undoManager` is the undo
/// stack typing and edits go on (the open file's own, so ⌘Z stays in the
/// file); nil = the window's.
public struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    let language: SyntaxLanguage?
    let documentVersion: Int
    let reloadVersion: Int
    let fontSize: CGFloat
    let wrapsLines: Bool
    /// Select a line's match, scroll it to the middle and focus the
    /// editor; each new `id` applies once, after the text it belongs to.
    let jump: EditorJump?
    let edit: EditorEdit?
    let onTopLineChange: ((Double) -> Void)?
    /// The viewer's find bar (`.findBar(find, pane: .text)` over this
    /// editor); without one, AppKit's own find bar.
    let find: FindSession?
    /// ⌘-click / ⌘B code navigation over the checkout (`Navigation/`);
    /// off without a context and the file's absolute path.
    let navigation: CodeNavigationContext?
    let filePath: String?
    let undoManager: UndoManager?
    /// False shows the text read-only (selectable, findable, no typing).
    let isEditable: Bool
    /// The worktree's code intelligence (`OrchestratorCodeIntel`): language
    /// servers and the index behind completion. Nil = the document's own
    /// words and the language's keywords.
    let intelligence: EditorIntelligence?

    public init(
        text: Binding<String>,
        language: SyntaxLanguage?,
        documentVersion: Int,
        reloadVersion: Int = 0,
        fontSize: CGFloat,
        wrapsLines: Bool = false,
        jump: EditorJump? = nil,
        edit: EditorEdit? = nil,
        onTopLineChange: ((Double) -> Void)? = nil,
        find: FindSession? = nil,
        navigation: CodeNavigationContext? = nil,
        filePath: String? = nil,
        undoManager: UndoManager? = nil,
        isEditable: Bool = true,
        intelligence: EditorIntelligence? = nil
    ) {
        self._text = text
        self.language = language
        self.documentVersion = documentVersion
        self.reloadVersion = reloadVersion
        self.fontSize = fontSize
        self.wrapsLines = wrapsLines
        self.jump = jump
        self.edit = edit
        self.onTopLineChange = onTopLineChange
        self.find = find
        self.navigation = navigation
        self.filePath = filePath
        self.undoManager = undoManager
        self.isEditable = isEditable
        self.intelligence = intelligence
    }

    public func makeCoordinator() -> Coordinator { Coordinator(self) }

    public func makeNSView(context: Context) -> NSScrollView {
        let textView = CodeTextView(usingTextLayoutManager: false)
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = find == nil
        textView.isIncrementalSearchingEnabled = find == nil
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.drawsBackground = true
        textView.backgroundColor = SyntaxTheme.background
        textView.insertionPointColor = SyntaxTheme.cursor
        textView.selectedTextAttributes = [.backgroundColor: SyntaxTheme.selection]
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width, .height]

        let scrollView = NSScrollView()
        scrollView.drawsBackground = true
        scrollView.backgroundColor = SyntaxTheme.background
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = textView
        scrollView.contentView.postsBoundsChangedNotifications = true

        let ruler = LineNumberRuler(textView: textView)
        // NSRulerView draws its edge lines past its bounds: unclipped, they
        // run up through the bars above the viewer to the window's top.
        ruler.clipsToBounds = true
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true

        let coordinator = context.coordinator
        coordinator.textView = textView
        textView.finder = TextViewFinder(textView: textView)
        textView.brackets = BracketHighlighter(textView: textView)
        coordinator.ruler = ruler
        textView.delegate = coordinator
        coordinator.observeScrolling(scrollView)
        coordinator.apply(self, force: true)
        return scrollView
    }

    public func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.apply(self, force: false)
    }

    /// The text view's undo actions die with it: a stack that outlives the
    /// editor (the document's) must not keep them.
    public static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.parentUndoManager?.removeAllActions()
        coordinator.closeDocument()
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextViewDelegate {
        private var parent: CodeEditor
        weak var textView: NSTextView?
        weak var ruler: LineNumberRuler?
        private var highlighter: TextViewHighlighter?
        private var version: Int?
        private var reloadVersion = 0
        private var language: SyntaxLanguage?
        private var fontSize: CGFloat = 0
        private var wraps: Bool?
        private var styles: SoftWrap.Styles?
        private var jumpID: UUID?
        private var editID: UUID?
        /// A disk reload is being applied: not an edit to send back out.
        private var reloading = false
        /// The span the last edit left behind, for restyling its lines.
        private var lastEdit: NSRange?
        private var lastTopLine: Double?
        /// The document the intelligence has open, and which one has it.
        private var syncedPath: String?
        private weak var syncedIntelligence: EditorIntelligence?
        private let buffer = BufferIntelligence()
        private lazy var untitledPath = "untitled:" + UUID().uuidString
        /// A whole new text is going in: not an edit to report.
        private var replacingDocument = false
        private var storageObserver: NSObjectProtocol?

        init(_ parent: CodeEditor) {
            self.parent = parent
        }

        func apply(_ editor: CodeEditor, force: Bool) {
            parent = editor
            guard let textView else { return }
            if textView.isEditable != editor.isEditable { textView.isEditable = editor.isEditable }
            if let codeView = textView as? CodeTextView {
                codeView.navigator.context = editor.navigation
                codeView.navigator.filePath = editor.filePath
            }
            observeEdits(textView)
            if let find = editor.find, let finder = (textView as? CodeTextView)?.finder {
                (textView as? CodeTextView)?.findSession = find
                finder.session = find
                find.register(finder, for: .text)
            }
            let fontChanged = force || editor.fontSize != fontSize
            if fontChanged {
                fontSize = editor.fontSize
                let font = NSFont.monospacedSystemFont(ofSize: editor.fontSize, weight: .regular)
                let styles = SoftWrap.Styles(font: font)
                self.styles = styles
                textView.font = font
                textView.defaultParagraphStyle = styles.base
                textView.typingAttributes = [.font: font, .foregroundColor: SyntaxTheme.text, .paragraphStyle: styles.base]
                ruler?.font = NSFont.monospacedDigitSystemFont(ofSize: max(editor.fontSize - 2, 9), weight: .regular)
            }
            let newDocument = force || editor.documentVersion != version
            defer {
                applyEdit(editor.edit, newDocument: newDocument)
                applyJump(editor.jump)
            }
            let newLanguage = force || editor.language != language
            let reloaded = !newDocument && editor.reloadVersion != reloadVersion
            reloadVersion = editor.reloadVersion
            if !newDocument, !newLanguage, syncedPath != nil,
               (editor.intelligence ?? buffer) !== syncedIntelligence || (editor.filePath ?? untitledPath) != syncedPath {
                // The same text in another worktree's hands.
                closeDocument()
                openDocument(editor, in: textView)
            }
            let wrapChanged = editor.wrapsLines != wraps
            if wrapChanged { setWrapping(editor.wrapsLines, in: textView) }
            if reloaded, !newLanguage {
                reload(editor.text, in: textView)
                return
            }
            guard newDocument || newLanguage else {
                if fontChanged, !wrapChanged { restyleAll(textView) }
                return
            }
            version = editor.documentVersion
            // Another file or another language: stop the old highlighter and
            // build a fresh one once the text is in place. A dropped Neon
            // highlighter's in-flight work used to finish later and paint its
            // file's colors over the new text at the same offsets.
            highlighter?.stop()
            highlighter = nil
            settleTask?.cancel()
            pendingLargeEdit = false
            closeDocument()
            if newDocument {
                replacingDocument = true
                defer { replacingDocument = false }
                textView.string = editor.text
                textView.textStorage?.setAttributes(textView.typingAttributes, range: NSRange(location: 0, length: textView.textStorage?.length ?? 0))
                textView.undoManager?.removeAllActions()
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                textView.scrollToBeginningOfDocument(nil)
            }
            language = editor.language
            (textView as? CodeTextView)?.brackets?.syntax = BracketSyntax(editor.language)
            if newDocument || fontChanged { restyleAll(textView) }
            if let layoutManager = textView.layoutManager {
                let all = NSRange(location: 0, length: textView.textStorage?.length ?? 0)
                layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
            }
            highlighter = Self.makeHighlighter(for: textView, language: editor.language)
            ruler?.textDidChange()
            (textView as? CodeTextView)?.finder?.textDidChange()
            openDocument(editor, in: textView)
        }

        // MARK: Code intelligence

        /// Reports every edit to the intelligence, in order, as the range
        /// it replaced and the new text (every edit path ends here).
        private func observeEdits(_ textView: NSTextView) {
            guard storageObserver == nil, let storage = textView.textStorage else { return }
            storageObserver = NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil
            ) { [weak self] note in
                guard let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
                let edited = storage.editedRange
                let delta = storage.changeInLength
                let replacement = NSMaxRange(edited) <= storage.length ? (storage.string as NSString).substring(with: edited) : ""
                MainActor.assumeIsolated {
                    guard let self, !self.replacingDocument, let path = self.syncedPath, let intelligence = self.syncedIntelligence else { return }
                    intelligence.documentChanged(path: path, replacing: NSRange(location: edited.location, length: edited.length - delta), with: replacement)
                }
            }
        }

        private func openDocument(_ editor: CodeEditor, in textView: NSTextView) {
            let intelligence = editor.intelligence ?? buffer
            let path = editor.filePath ?? untitledPath
            syncedPath = path
            syncedIntelligence = intelligence
            intelligence.documentOpened(path: path, language: editor.language, text: textView.string)
            if let completion = (textView as? CodeTextView)?.completion {
                completion.close()
                completion.endSnippet()
                completion.intelligence = intelligence
                completion.path = path
                completion.language = editor.language
            }
        }

        func closeDocument() {
            if let path = syncedPath { syncedIntelligence?.documentClosed(path: path) }
            syncedPath = nil
            syncedIntelligence = nil
        }

        // MARK: Soft wrap

        /// Wraps at the view's width, or scrolls sideways; the line at the
        /// top of the view stays at the top.
        private func setWrapping(_ on: Bool, in textView: NSTextView) {
            let first = wraps == nil
            wraps = on
            guard let scrollView = textView.enclosingScrollView, let container = textView.textContainer else { return }
            let anchor = first ? nil : topCharacter(in: textView)
            if on {
                scrollView.hasHorizontalScroller = false
                textView.isHorizontallyResizable = false
                textView.setFrameSize(NSSize(width: scrollView.contentSize.width, height: textView.frame.height))
                container.widthTracksTextView = true
            } else {
                container.widthTracksTextView = false
                container.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                textView.isHorizontallyResizable = true
                scrollView.hasHorizontalScroller = true
            }
            if !first { restyleAll(textView) }
            if let anchor { scroll(toCharacter: anchor, in: textView) }
            ruler?.needsDisplay = true
        }

        /// Every line's paragraph style: hanging while wrapping, the base
        /// style (tab stops only) otherwise.
        private func restyleAll(_ textView: NSTextView) {
            guard let storage = textView.textStorage, let styles else { return }
            if wraps == true {
                SoftWrap.apply(to: storage, styles: styles, markdown: language == .markdown)
            } else {
                SoftWrap.reset(storage, styles: styles)
            }
        }

        /// After an edit: the touched lines' indentation may have changed.
        private func restyleEdited(_ textView: NSTextView) {
            guard wraps == true, let range = lastEdit, let storage = textView.textStorage, let styles else { return }
            lastEdit = nil
            SoftWrap.apply(to: storage, in: range, styles: styles, markdown: language == .markdown)
        }

        private func topCharacter(in textView: NSTextView) -> Int? {
            guard let layoutManager = textView.layoutManager, let container = textView.textContainer else { return nil }
            let top = NSPoint(x: 0, y: textView.visibleRect.minY - textView.textContainerOrigin.y + 1)
            let glyph = layoutManager.glyphIndex(for: top, in: container)
            return layoutManager.characterIndexForGlyph(at: glyph)
        }

        private func scroll(toCharacter character: Int, in textView: NSTextView) {
            guard let layoutManager = textView.layoutManager, let clip = textView.enclosingScrollView?.contentView else { return }
            let length = (textView.string as NSString).length
            guard length > 0 else { return }
            let range = NSRange(location: min(character, length - 1), length: 0)
            layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: NSMaxRange(range) + 1))
            let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            clip.scroll(to: NSPoint(x: 0, y: max(0, fragment.minY + textView.textContainerOrigin.y)))
            textView.enclosingScrollView?.reflectScrolledClipView(clip)
        }

        // MARK: Scroll reporting

        func observeScrolling(_ scrollView: NSScrollView) {
            NotificationCenter.default.addObserver(
                self, selector: #selector(boundsChanged),
                name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        }

        @objc private func boundsChanged(_ note: Notification) {
            reportTopLine()
        }

        /// The line at the top of the view, plus how far into it (by its
        /// rows) the view has scrolled.
        private func reportTopLine() {
            guard let report = parent.onTopLineChange, let textView, let ruler,
                  let layoutManager = textView.layoutManager, let character = topCharacter(in: textView) else { return }
            let index = ruler.line(at: character)
            let start = ruler.start(ofLine: index)
            let next = index + 1 < ruler.lineCount ? ruler.start(ofLine: index + 1) : (textView.string as NSString).length
            var fraction = 0.0
            if next > start {
                let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: start, length: next - start), actualCharacterRange: nil)
                let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textView.textContainer!)
                let top = textView.visibleRect.minY - textView.textContainerOrigin.y
                if rect.height > 0 { fraction = min(max((top - rect.minY) / rect.height, 0), 0.999) }
            }
            let line = Double(index + 1) + fraction
            guard line != lastTopLine else { return }
            lastTopLine = line
            report(line)
        }

        // MARK: Reload

        /// The same file changed on disk: replace only the span that
        /// differs, through the text view's own edit path (what typing over
        /// a selection takes), keeping the caret and the scroll position.
        private func reload(_ text: String, in textView: NSTextView) {
            guard let storage = textView.textStorage, textView.string != text else { return }
            let old = textView.string as NSString
            let new = text as NSString
            let change = Self.changedRange(from: old, to: new)
            let selection = textView.selectedRange()
            let clip = textView.enclosingScrollView?.contentView
            let origin = clip?.bounds.origin
            let replacement = new.substring(with: change.new)
            reloading = true
            if textView.shouldChangeText(in: change.old, replacementString: replacement) {
                storage.replaceCharacters(in: change.old, with: NSAttributedString(string: replacement, attributes: textView.typingAttributes))
                textView.didChangeText()
            }
            reloading = false
            restyleEdited(textView)
            textView.undoManager?.removeAllActions()
            let length = new.length
            let location = min(selection.location, length)
            textView.setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
            if let clip, let origin {
                clip.scroll(to: origin)
                textView.enclosingScrollView?.reflectScrolledClipView(clip)
            }
            ruler?.textDidChange()
            (textView as? CodeTextView)?.finder?.textDidChange()
            editSettled(large: true)
        }

        /// The differing middle of two texts: `old` in the old text, `new`
        /// in the new one, after the common prefix and suffix (in whole
        /// UTF-16 units, never splitting a surrogate pair).
        static func changedRange(from old: NSString, to new: NSString) -> (old: NSRange, new: NSRange) {
            let oldLength = old.length, newLength = new.length
            var prefix = 0
            let maxPrefix = min(oldLength, newLength)
            while prefix < maxPrefix, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
            if prefix > 0, CFStringIsSurrogateHighCharacter(old.character(at: prefix - 1)) { prefix -= 1 }
            var suffix = 0
            let maxSuffix = maxPrefix - prefix
            while suffix < maxSuffix, old.character(at: oldLength - 1 - suffix) == new.character(at: newLength - 1 - suffix) { suffix += 1 }
            if suffix > 0, CFStringIsSurrogateLowCharacter(old.character(at: oldLength - suffix)) { suffix -= 1 }
            return (NSRange(location: prefix, length: oldLength - prefix - suffix),
                    NSRange(location: prefix, length: newLength - prefix - suffix))
        }

        // MARK: Edit

        /// Replaces the differing span through the text view's own edit
        /// path, so it's one undo step and flows out like typing. An edit
        /// already pending when a new document loads belongs to the old one.
        private func applyEdit(_ edit: EditorEdit?, newDocument: Bool) {
            guard let edit, edit.id != editID else { return }
            editID = edit.id
            guard !newDocument, let textView, let storage = textView.textStorage, textView.string != edit.text else { return }
            let change = Self.changedRange(from: textView.string as NSString, to: edit.text as NSString)
            let replacement = (edit.text as NSString).substring(with: change.new)
            let selection = textView.selectedRange()
            guard textView.shouldChangeText(in: change.old, replacementString: replacement) else { return }
            storage.replaceCharacters(in: change.old, with: NSAttributedString(string: replacement, attributes: textView.typingAttributes))
            textView.didChangeText()
            textView.undoManager?.setActionName(edit.actionName)
            let length = (edit.text as NSString).length
            textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
            editSettled(large: true)
        }

        // MARK: Jump

        /// Waits a turn so a just-loaded document is laid out first.
        private func applyJump(_ jump: EditorJump?) {
            guard let jump, jump.id != jumpID else { return }
            jumpID = jump.id
            guard jump.isFresh else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let textView = self.textView else { return }
                if let line = jump.line {
                    let range = Self.range(of: jump, line: line, in: textView.string as NSString)
                    textView.setSelectedRange(range)
                    Self.center(range, in: textView)
                    textView.showFindIndicator(for: range)
                }
                textView.window?.makeFirstResponder(textView)
            }
        }

        /// The match on 1-based `line`, clamped to the text.
        static func range(of jump: EditorJump, line: Int, in text: NSString) -> NSRange {
            var start = 0
            var current = 1
            while current < line, start < text.length {
                start = NSMaxRange(text.lineRange(for: NSRange(location: start, length: 0)))
                current += 1
            }
            start = min(start, text.length)
            var lineEnd = 0
            text.getLineStart(nil, end: nil, contentsEnd: &lineEnd, for: NSRange(location: start, length: 0))
            let location = min(start + jump.utf16Column, lineEnd)
            return NSRange(location: location, length: min(jump.utf16Length, lineEnd - location))
        }

        private static func center(_ range: NSRange, in textView: NSTextView) {
            guard let layoutManager = textView.layoutManager, let container = textView.textContainer,
                  let clip = textView.enclosingScrollView?.contentView else { return }
            layoutManager.ensureLayout(forCharacterRange: range)
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
            let y = max(0, rect.midY + textView.textContainerInset.height - clip.bounds.height / 2)
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            textView.enclosingScrollView?.reflectScrolledClipView(clip)
            textView.scrollRangeToVisible(range)
        }

        // MARK: Highlighting

        static func makeHighlighter(for textView: NSTextView, language: SyntaxLanguage?) -> TextViewHighlighter? {
            guard let language, let root = try? SyntaxQueries.configuration(for: language) else { return nil }
            let config = TextViewHighlighter.Configuration(
                languageConfiguration: root,
                attributeProvider: { token in
                    guard let color = SyntaxTheme.color(for: token.name) else { return [:] }
                    return [.foregroundColor: color]
                },
                languageProvider: { name in
                    // Injections: Markdown's inline text and fenced code,
                    // HTML's <script> / <style>.
                    SyntaxLanguage.named(name).flatMap { try? SyntaxQueries.configuration(for: $0) }
                },
                locationTransformer: { _ in nil }
            )
            return try? TextViewHighlighter(textView: textView, configuration: config)
        }

        /// A large edit (a paste, a reload, an agent's rewrite) since the
        /// last settle.
        private var pendingLargeEdit = false
        private var settleTask: Task<Void, Never>?

        /// Characters an edit replaces plus inserts beyond which it's large.
        static let largeEdit = 32

        /// Neon keeps small edits right, but after a large one its lazy
        /// background reparse can leave a few tokens wrong (identifiers
        /// colored as types by a `#match?` rule) and keep them. A fresh
        /// highlighter is always right, so one is built once edits settle;
        /// the colors on screen stay until it repaints, so nothing flashes.
        private func editSettled(large: Bool) {
            if large { pendingLargeEdit = true }
            guard pendingLargeEdit else { return }
            settleTask?.cancel()
            settleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard let self, !Task.isCancelled, self.pendingLargeEdit, let textView = self.textView else { return }
                self.pendingLargeEdit = false
                self.highlighter?.stop()
                self.highlighter = Self.makeHighlighter(for: textView, language: self.language)
            }
        }

        // MARK: NSTextViewDelegate

        var parentUndoManager: UndoManager? { parent.undoManager }

        public func undoManager(for view: NSTextView) -> UndoManager? {
            parent.undoManager ?? view.window?.undoManager
        }

        public func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            let inserted = (replacementString as NSString?)?.length ?? 0
            if range.length + inserted > Self.largeEdit { pendingLargeEdit = true }
            lastEdit = NSRange(location: range.location, length: inserted)
            return true
        }

        public func textDidChange(_ notification: Notification) {
            guard let textView, !reloading else { return }
            restyleEdited(textView)
            parent.text = textView.string
            ruler?.textDidChange()
            editSettled(large: false)
            (textView as? CodeTextView)?.finder?.textDidChange()
        }

        public func textViewDidChangeSelection(_ notification: Notification) {
            ruler?.needsDisplay = true
            (textView as? CodeTextView)?.finder?.selectionDidChange()
        }
    }
}
