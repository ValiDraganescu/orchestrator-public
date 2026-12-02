import AppKit

/// Drives code navigation for one editor: works out what a ⌘-click (or ⌘B
/// at the caret) is on, opens a file straight away, or shows the
/// declarations / usages popover under the name. Owned by `CodeTextView`.
@MainActor
final class EditorNavigator: NSObject, NSPopoverDelegate {
    weak var textView: CodeTextView?
    var context: CodeNavigationContext?
    /// The open file (absolute); navigation is off without one.
    var filePath: String?

    private var popover: NSPopover?
    private var task: Task<Void, Never>?
    /// The popover's model while it shows (tests read it).
    private(set) weak var currentModel: NavigationPopoverModel?

    var isEnabled: Bool { context != nil && filePath != nil }

    /// Navigate from a UTF-16 offset of the text view's text.
    func navigate(at offset: Int) {
        guard let textView, let context, let filePath else { return }
        task?.cancel()
        closePopover()
        let text = textView.string
        let anchor = CodeNavigator.hoverRange(at: offset, in: text) ?? NSRange(location: offset, length: 0)
        task = Task { [weak self] in
            let files = await context.files()
            let root = context.root
            let target = await Task.detached(priority: .userInitiated) {
                CodeNavigator.target(at: offset, in: text, path: filePath, root: root, files: files)
            }.value
            guard let self, !Task.isCancelled else { return }
            switch target {
            case .file(let path):
                context.recordJump(from: self.currentLocation)
                context.open(path)
            case .unresolved(let spec):
                self.showPopover(self.makeModel(.message("Cannot find \u{201C}\(spec)\u{201D}")), anchor: anchor)
            case .nothing:
                NSSound.beep()
            case .symbol(let query):
                let model = self.makeModel(.searching(query.name))
                let search = Task.detached(priority: .userInitiated) {
                    CodeNavigator.search(query, text: text, root: root, files: files, isCancelled: { Task.isCancelled })
                }
                // "Finding…" only for a slow search, so a direct jump doesn't flash it.
                let spinner = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled else { return }
                    self?.showPopover(model, anchor: anchor)
                }
                let result = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
                spinner.cancel()
                guard !Task.isCancelled else { return }
                // One declaration, clicked somewhere else: go there (JetBrains'
                // ⌘-click). On the declaration itself: its usages.
                if let only = result.declarations.first, result.declarations.count == 1,
                   !(only.path == query.filePath && only.utf16Offset == query.clickRange.location) {
                    self.closePopover()
                    self.open(only)
                    return
                }
                if self.currentModel !== model { self.showPopover(model, anchor: anchor) }
                model.show(result)
            }
        }
    }

    /// A popover model at the editor's text scale, allowed most of the
    /// editor's screen.
    private func makeModel(_ state: NavigationPopoverModel.State) -> NavigationPopoverModel {
        let scale = (textView?.font?.pointSize ?? 13) / 13
        let screen = textView?.window?.screen?.visibleFrame.size ?? NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        return NavigationPopoverModel(state: state, scale: scale, maxSize: CGSize(width: screen.width * 0.8, height: screen.height * 0.6))
    }

    private func showPopover(_ model: NavigationPopoverModel, anchor: NSRange) {
        guard let textView, let context, textView.window != nil else { return }
        model.onOpen = { [weak self] hit in
            self?.closePopover()
            self?.open(hit)
        }
        model.onClose = { [weak self] in self?.closePopover() }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = NavigationPopoverController(model: model)
        popover.delegate = self
        self.popover = popover
        currentModel = model
        popover.show(relativeTo: textView.rect(for: anchor), of: textView, preferredEdge: .maxY)
    }

    private func open(_ hit: NavigationHit) {
        guard let context else { return }
        context.recordJump(from: currentLocation)
        context.open(hit.path, line: hit.line, utf16Column: hit.utf16Column, utf16Length: hit.utf16Length)
    }

    /// ⌘[ / ⌘] (and the mouse's back / forward buttons).
    func goBack() { context?.goBack(from: currentLocation) }
    func goForward() { context?.goForward(from: currentLocation) }

    /// Where the caret is now.
    var currentLocation: CodeNavigationContext.Location? {
        guard let textView, let filePath else { return nil }
        let text = textView.string as NSString
        let caret = min(textView.selectedRange().location, text.length)
        var line = 1
        var lineStart = 0
        var i = 0
        while i < caret {
            if text.character(at: i) == 0x0A {
                line += 1
                lineStart = i + 1
            }
            i += 1
        }
        return CodeNavigationContext.Location(path: filePath, line: line, utf16Column: caret - lineStart)
    }

    func closePopover() {
        popover?.close()
        popover = nil
    }

    nonisolated func popoverDidClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            if (notification.object as? NSPopover) === popover { popover = nil }
        }
    }
}

extension CodeTextView {
    /// A text range's rect in view coordinates (its first line), for anchoring.
    func rect(for range: NSRange) -> NSRect {
        guard let layoutManager, let container = textContainer else { return bounds }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphs.length > 0 ? glyphs : NSRange(location: glyphs.location, length: 0), in: container)
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        if rect.width < 1 { rect.size.width = 1 }
        return rect
    }
}
