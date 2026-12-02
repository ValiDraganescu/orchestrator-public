import AppKit

/// The ⌘F bar over a terminal: query field, match counter, case and
/// regex toggles, older/newer, close. Pure view: `TerminalHostView+Find`
/// owns the search and wires the callbacks.
///
///   ┌──────────────────────────────────────────────────────┐
///   │ ⌕ [query            ] 12/40  Aa  .*   ↑  ↓   ×       │
///   └──────────────────────────────────────────────────────┘
final class TerminalFindBar: NSView, NSTextFieldDelegate {
    var onQueryChange: ((String) -> Void)?
    /// Up the scrollback (↩, ↑, ⌘G): the terminal's newest output is at
    /// the bottom, so "next" while reading back means older.
    var onOlder: (() -> Void)?
    var onNewer: (() -> Void)?
    var onOptionsChange: (() -> Void)?
    var onClose: (() -> Void)?

    private let field = NSTextField()
    private let counter = NSTextField(labelWithString: "")
    private let caseButton = TerminalFindBar.toggle("Aa", tooltip: "Match Case")
    private let regexButton = TerminalFindBar.toggle(".*", tooltip: "Regular Expression")
    private let olderButton = TerminalFindBar.button("chevron.up", tooltip: "Older match (↩ or ↑)")
    private let newerButton = TerminalFindBar.button("chevron.down", tooltip: "Newer match (⇧↩ or ↓)")
    private let closeButton = TerminalFindBar.button("xmark", tooltip: "Close (Esc)")

    var query: String {
        get { field.stringValue }
        set { field.stringValue = newValue }
    }

    var counterText: String { counter.stringValue }
    var caseSensitive: Bool { caseButton.state == .on }
    var regex: Bool { regexButton.state == .on }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    /// `index` is 1-based from the top of the scrollback, 0 when no match
    /// is current (output arrived since the last step). `capped` means the
    /// count stopped at its limit.
    func showCount(index: Int, total: Int, capped: Bool) {
        let totalText = capped ? "\(total)+" : "\(total)"
        if query.isEmpty {
            counter.stringValue = ""
        } else if total == 0 {
            counter.stringValue = "No matches"
        } else if index > 0 {
            counter.stringValue = "\(index)/\(totalText)"
        } else {
            counter.stringValue = total == 1 ? "1 match" : "\(totalText) matches"
        }
        let missing = !query.isEmpty && total == 0
        counter.textColor = missing ? NSColor.systemRed.withAlphaComponent(0.85) : .secondaryLabelColor
        olderButton.isEnabled = total > 0
        newerButton.isEnabled = total > 0
    }

    /// An invalid regex counts nothing; say so instead of "No matches".
    func showInvalidPattern() {
        counter.stringValue = "Bad pattern"
        counter.textColor = NSColor.systemRed.withAlphaComponent(0.85)
        olderButton.isEnabled = false
        newerButton.isEnabled = false
    }

    func focus() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    var hasFocus: Bool {
        guard let editor = field.currentEditor() else { return false }
        return window?.firstResponder === editor
    }

    // MARK: Layout

    private func setUp() {
        wantsLayer = true
        // A floating control over the text: the system's Liquid Glass
        // (`NSGlassEffectView`) behind the controls, following the
        // window's light or dark appearance.
        let ground = NSGlassEffectView(frame: bounds)
        ground.cornerRadius = 10
        ground.autoresizingMask = [.width, .height]
        addSubview(ground, positioned: .below, relativeTo: nil)

        let glass = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil) ?? NSImage())
        glass.contentTintColor = .secondaryLabelColor
        glass.symbolConfiguration = .init(pointSize: 11, weight: .medium)

        field.placeholderString = "Find in terminal"
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12)
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)

        counter.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        counter.textColor = .secondaryLabelColor
        counter.alignment = .right
        counter.setContentCompressionResistancePriority(.required, for: .horizontal)

        caseButton.target = self
        caseButton.action = #selector(optionsChanged)
        regexButton.target = self
        regexButton.action = #selector(optionsChanged)
        olderButton.target = self
        olderButton.action = #selector(olderTapped)
        newerButton.target = self
        newerButton.action = #selector(newerTapped)
        closeButton.target = self
        closeButton.action = #selector(closeTapped)

        let stack = NSStackView(views: [glass, field, counter, caseButton, regexButton, olderButton, newerButton, closeButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.setCustomSpacing(6, after: glass)
        stack.setCustomSpacing(8, after: counter)
        stack.setCustomSpacing(8, after: regexButton)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 150),
            counter.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
        ])
        showCount(index: 0, total: 0, capped: false)
    }

    private static func button(_ symbol: String, tooltip: String) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip) ?? NSImage()
        let b = NSButton(image: image, target: nil, action: nil)
        b.isBordered = false
        b.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        b.contentTintColor = .secondaryLabelColor
        b.toolTip = tooltip
        b.widthAnchor.constraint(equalToConstant: 20).isActive = true
        b.heightAnchor.constraint(equalToConstant: 20).isActive = true
        return b
    }

    private static func toggle(_ title: String, tooltip: String) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        b.setButtonType(.pushOnPushOff)
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.cornerRadius = 4
        b.toolTip = tooltip
        b.widthAnchor.constraint(equalToConstant: 26).isActive = true
        b.heightAnchor.constraint(equalToConstant: 20).isActive = true
        styleToggle(b)
        return b
    }

    /// Flat when off, filled with the accent when on.
    private static func styleToggle(_ b: NSButton) {
        let on = b.state == .on
        b.attributedTitle = NSAttributedString(string: b.title, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: on ? NSColor.white : NSColor.secondaryLabelColor,
        ])
        b.layer?.backgroundColor = on ? NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor : NSColor.clear.cgColor
    }

    // MARK: Actions

    @objc private func optionsChanged() {
        Self.styleToggle(caseButton)
        Self.styleToggle(regexButton)
        onOptionsChange?()
    }
    @objc private func olderTapped() { onOlder?() }
    @objc private func newerTapped() { onNewer?() }
    @objc private func closeTapped() { onClose?() }

    func controlTextDidChange(_ obj: Notification) {
        onQueryChange?(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { onNewer?() } else { onOlder?() }
        case #selector(NSResponder.moveUp(_:)):
            onOlder?()
        case #selector(NSResponder.moveDown(_:)):
            onNewer?()
        default:
            return false
        }
        return true
    }

    /// ⌘G / ⇧⌘G step while the field has focus (no menu item claims them),
    /// and ⌘F again re-selects the query.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard hasFocus else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()
        switch (key, flags) {
        case ("g", [.command]): onOlder?()
        case ("g", [.command, .shift]): onNewer?()
        case ("f", [.command]): focus()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}
