import AppKit

/// The selected suggestion's details beside the list: its signature,
/// syntax colored in the file's language, then its documentation
/// (Markdown: paragraphs, inline code, emphasis, links, lists, fenced code
/// colored by its fence's language). Like the list, never key.
@MainActor
final class CompletionDetailsWindow: NSPanel {
    private let textView = NSTextView()
    private let scroll = NSScrollView()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 420, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        hasShadow = true
        backgroundColor = .clear
        isOpaque = false
        hidesOnDeactivate = false
        animationBehavior = .none
        let background = CompletionPanelBackground()
        contentView = background
        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 2),
            scroll.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -2),
            scroll.topAnchor.constraint(equalTo: background.topAnchor, constant: 2),
            scroll.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -2),
        ])
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Shows `item`'s details beside `list` (right of it when the screen
    /// has room, else left), top-aligned with it; hides when it has none.
    func show(_ item: CodeCompletion, language: SyntaxLanguage?, font: NSFont, beside list: NSRect, parent: NSWindow) {
        let content = Self.content(item, language: language, font: font)
        guard content.length > 0 else { return dismiss() }
        appearance = parent.effectiveAppearance
        textView.textStorage?.setAttributedString(content)
        let width = min(max(list.width, 360), 520)
        guard let container = textView.textContainer, let layout = textView.layoutManager else { return }
        container.containerSize = NSSize(width: width - 4 - 16, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let textHeight = layout.usedRect(for: container).height + 16
        let height = min(max(textHeight + 4, 32), 380)
        let screen = parent.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        var x = list.maxX + 4
        if x + width > screen.maxX { x = list.minX - 4 - width }
        x = max(x, screen.minX + 4)
        let y = list.maxY - height
        setFrame(NSRect(x: x, y: max(y, screen.minY + 4), width: width, height: height), display: true)
        textView.frame = NSRect(x: 0, y: 0, width: width - 4, height: max(textHeight, height - 4))
        textView.scroll(.zero)
        if parent.childWindows?.contains(self) != true { parent.addChildWindow(self, ordered: .above) }
        orderFront(nil)
    }

    func dismiss() {
        parent?.removeChildWindow(self)
        orderOut(nil)
    }

    // MARK: Content

    static func content(_ item: CodeCompletion, language: SyntaxLanguage?, font: NSFont) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let code = NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
        let body = NSFont.systemFont(ofSize: font.pointSize)
        let docs = item.documentation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // A detail that repeats the label (a keyword) or what the row
        // already shows on its right (`Int`) says nothing more.
        if let detail = item.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty, detail != item.label,
           !docs.isEmpty || detail != CompletionListWindow.rightText(item) {
            out.append(highlighted(detail, language: language, font: code))
        }
        if !docs.isEmpty {
            if out.length > 0 { out.append(NSAttributedString(string: "\n\n", attributes: [.font: NSFont.systemFont(ofSize: 4)])) }
            out.append(markdown(docs, body: body, code: code, language: language))
        }
        return out
    }

    static func highlighted(_ text: String, language: SyntaxLanguage?, font: NSFont) -> NSAttributedString {
        let out = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: SyntaxTheme.text])
        if let language {
            for run in SyntaxHighlighter.runs(in: text, language: language) where NSMaxRange(run.range) <= out.length {
                if let color = SyntaxTheme.color(for: run.name) { out.addAttribute(.foregroundColor, value: color, range: run.range) }
            }
        }
        return out
    }

    /// A small Markdown renderer for documentation: fenced code, headings,
    /// list items and paragraphs with inline styles.
    static func markdown(_ text: String, body: NSFont, code: NSFont, language: SyntaxLanguage?) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 4
        paragraph.lineSpacing = 1
        var lines = text.components(separatedBy: "\n")[...]
        var first = true
        func newline() { if !first { out.append(NSAttributedString(string: "\n", attributes: [.font: body])) }; first = false }
        while let line = lines.popFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                let fence = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var block: [String] = []
                while let next = lines.popFirst(), !next.trimmingCharacters(in: .whitespaces).hasPrefix("```") { block.append(next) }
                newline()
                let blockLanguage = fence.isEmpty ? language : SyntaxLanguage.named(fence)
                out.append(highlighted(block.joined(separator: "\n"), language: blockLanguage, font: code))
                continue
            }
            if trimmed.isEmpty {
                if !first { out.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 4)])) }
                continue
            }
            newline()
            if trimmed.hasPrefix("#") {
                let heading = trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                out.append(inline(heading, body: NSFont.systemFont(ofSize: body.pointSize, weight: .semibold), code: code, paragraph: paragraph))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                out.append(inline("•  " + trimmed.dropFirst(2), body: body, code: code, paragraph: paragraph))
            } else if trimmed == "---" || trimmed == "***" {
                out.append(NSAttributedString(string: "────────", attributes: [.font: body, .foregroundColor: SyntaxTheme.comment]))
            } else {
                out.append(inline(String(line), body: body, code: code, paragraph: paragraph))
            }
        }
        return out
    }

    private static func inline(_ text: String, body: NSFont, code: NSFont, paragraph: NSParagraphStyle) -> NSAttributedString {
        let base: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: SyntaxTheme.text, .paragraphStyle: paragraph]
        guard let parsed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return NSAttributedString(string: text, attributes: base)
        }
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            var attributes = base
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                attributes[.font] = code
                attributes[.foregroundColor] = SyntaxTheme.orange
            } else if intent.contains(.stronglyEmphasized) {
                attributes[.font] = NSFont.systemFont(ofSize: body.pointSize, weight: .semibold)
            } else if intent.contains(.emphasized) {
                attributes[.font] = NSFontManager.shared.convert(body, toHaveTrait: .italicFontMask)
            }
            if run.link != nil {
                attributes[.foregroundColor] = SyntaxTheme.blue
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            out.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
        return out
    }
}
