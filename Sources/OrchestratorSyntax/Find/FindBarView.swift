import AppKit
import OrchestratorShared

/// The file viewer's find bar, VS Code's find widget in the terminal find
/// bar's look: query, Match Case / Words / Regex, the counter,
/// previous / next, close; with Replace open (the chevron, ⌥⌘F) a second
/// row with the replacement, Replace and Replace All. Pure view:
/// `FindBar` binds it to a `FindSession`.
///
///   ┌──────────────────────────────────────────────────────────────┐
///   │ › [query                ] Aa  W  .*   3/12   ↑  ↓   ×        │
///   │   [replacement          ] Replace  All                       │
///   └──────────────────────────────────────────────────────────────┘
///
/// Keys in the query field: ↩ next, ⇧↩ previous (↓ / ↑ too), ⌘G / ⇧⌘G,
/// Esc closes; ⌥⌘C / ⌥⌘W / ⌥⌘R toggle the options. In the replacement
/// field: ↩ replaces and moves on, ⌘↩ replaces all.
final class FindBarView: NSView, NSTextFieldDelegate {
    var onQueryChange: ((TextFindQuery) -> Void)?
    var onReplacementChange: ((String) -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onReplace: (() -> Void)?
    var onReplaceAll: (() -> Void)?
    var onToggleReplace: (() -> Void)?
    var onClose: (() -> Void)?

    private let queryField = FindBarView.field("Find")
    private let replaceField = FindBarView.field("Replace")
    private let counter = NSTextField(labelWithString: "")
    private let disclosure = FindBarView.button("chevron.right", tooltip: "Toggle Replace (⌥⌘F)")
    private let caseButton = FindBarView.toggle("Aa", tooltip: "Match Case (⌥⌘C)")
    private let wordButton = FindBarView.toggle("W", tooltip: "Words (⌥⌘W)")
    private let regexButton = FindBarView.toggle(".*", tooltip: "Regex (⌥⌘R)")
    private let previousButton = FindBarView.button("chevron.up", tooltip: "Previous Match (⇧↩ or ⇧⌘G)")
    private let nextButton = FindBarView.button("chevron.down", tooltip: "Next Match (↩ or ⌘G)")
    private let closeButton = FindBarView.button("xmark", tooltip: "Close (Esc)")
    private let replaceButton = FindBarView.textButton("Replace", tooltip: "Replace (↩ in the replacement)")
    private let replaceAllButton = FindBarView.textButton("All", tooltip: "Replace All (⌘↩)")
    private var replaceRow: NSStackView!

    /// One row is 20pt, the rows 4pt apart, 5pt above and below.
    static func height(replaceOpen: Bool) -> CGFloat {
        replaceOpen ? 54 : 30
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    // MARK: State

    var query: TextFindQuery {
        TextFindQuery(text: queryField.stringValue, caseSensitive: caseButton.state == .on,
                      wholeWord: wordButton.state == .on, regex: regexButton.state == .on)
    }

    func show(query: TextFindQuery) {
        if queryField.stringValue != query.text { queryField.stringValue = query.text }
        set(caseButton, query.caseSensitive)
        set(wordButton, query.wholeWord)
        set(regexButton, query.regex)
    }

    func show(replacement: String) {
        if replaceField.stringValue != replacement { replaceField.stringValue = replacement }
    }

    /// The replace row (and the chevron that opens it) only where the
    /// content is editable.
    func show(canReplace: Bool, replaceOpen: Bool) {
        disclosure.isHidden = !canReplace
        replaceRow.isHidden = !(canReplace && replaceOpen)
        disclosure.image = NSImage(systemSymbolName: replaceOpen ? "chevron.down" : "chevron.right", accessibilityDescription: "Toggle Replace")
    }

    func show(status: FindSession.Status, queryEmpty: Bool) {
        var missing = false
        var total = 0
        switch status {
        case .idle:
            counter.stringValue = ""
        case .invalidPattern:
            counter.stringValue = "Bad pattern"
            missing = true
        case .matches(let index, let count, let capped):
            total = count
            let totalText = capped ? "\(count)+" : "\(count)"
            if queryEmpty {
                counter.stringValue = ""
            } else if count == 0 {
                counter.stringValue = "No matches"
                missing = true
            } else if index > 0 {
                counter.stringValue = "\(index)/\(totalText)"
            } else {
                counter.stringValue = count == 1 ? "1 match" : "\(totalText) matches"
            }
        }
        counter.textColor = missing ? NSColor.systemRed.withAlphaComponent(0.85) : .secondaryLabelColor
        previousButton.isEnabled = total > 0
        nextButton.isEnabled = total > 0
        replaceButton.isEnabled = total > 0
        replaceAllButton.isEnabled = total > 0
        queryField.textColor = missing && !queryEmpty ? NSColor.systemRed.withAlphaComponent(0.9) : .labelColor
    }

    func focusQuery() {
        window?.makeFirstResponder(queryField)
        queryField.currentEditor()?.selectAll(nil)
    }

    func focusReplacement() {
        guard !replaceRow.isHidden else { return focusQuery() }
        window?.makeFirstResponder(replaceField)
        replaceField.currentEditor()?.selectAll(nil)
    }

    var hasFocus: Bool {
        guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor else { return false }
        let owner = editor.delegate as? NSTextField
        return owner === queryField || owner === replaceField
    }

    private var replaceHasFocus: Bool {
        guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor else { return false }
        return (editor.delegate as? NSTextField) === replaceField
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

        queryField.delegate = self
        replaceField.delegate = self

        counter.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        counter.textColor = .secondaryLabelColor
        counter.alignment = .right
        counter.lineBreakMode = .byClipping
        counter.setContentCompressionResistancePriority(.required, for: .horizontal)

        for (control, action) in [
            (disclosure, #selector(toggleReplaceTapped)),
            (caseButton, #selector(optionsChanged)),
            (wordButton, #selector(optionsChanged)),
            (regexButton, #selector(optionsChanged)),
            (previousButton, #selector(previousTapped)),
            (nextButton, #selector(nextTapped)),
            (closeButton, #selector(closeTapped)),
            (replaceButton, #selector(replaceTapped)),
            (replaceAllButton, #selector(replaceAllTapped)),
        ] {
            control.target = self
            control.action = action
        }

        let findRow = NSStackView(views: [queryField, caseButton, wordButton, regexButton, counter, previousButton, nextButton, closeButton])
        findRow.orientation = .horizontal
        findRow.alignment = .centerY
        findRow.spacing = 3
        findRow.setCustomSpacing(6, after: queryField)
        findRow.setCustomSpacing(8, after: regexButton)
        findRow.setCustomSpacing(8, after: counter)
        findRow.setCustomSpacing(6, after: nextButton)

        replaceRow = NSStackView(views: [replaceField, replaceButton, replaceAllButton])
        replaceRow.orientation = .horizontal
        replaceRow.alignment = .centerY
        replaceRow.spacing = 4
        replaceRow.setCustomSpacing(6, after: replaceField)
        replaceRow.isHidden = true

        let rows = NSStackView(views: [findRow, replaceRow])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 4

        let outer = NSStackView(views: [disclosure, rows])
        outer.orientation = .horizontal
        outer.alignment = .top
        outer.spacing = 2
        outer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(outer)
        NSLayoutConstraint.activate([
            outer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            outer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            outer.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            outer.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -5),
            findRow.heightAnchor.constraint(equalToConstant: 20),
            replaceRow.heightAnchor.constraint(equalToConstant: 20),
            queryField.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
            replaceField.widthAnchor.constraint(equalTo: queryField.widthAnchor),
            counter.widthAnchor.constraint(greaterThanOrEqualToConstant: 62),
            findRow.trailingAnchor.constraint(equalTo: rows.trailingAnchor),
        ])
        show(status: .idle, queryEmpty: true)
    }

    private static func field(_ placeholder: String) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = placeholder
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = .quaternarySystemFill
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12)
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.wantsLayer = true
        field.layer?.cornerRadius = 4
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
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

    private static func textButton(_ title: String, tooltip: String) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        b.bezelStyle = .accessoryBarAction
        b.controlSize = .small
        b.font = .systemFont(ofSize: 11)
        b.toolTip = tooltip
        return b
    }

    private static func toggle(_ title: String, tooltip: String) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        b.setButtonType(.pushOnPushOff)
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.cornerRadius = 4
        b.toolTip = tooltip
        b.widthAnchor.constraint(equalToConstant: 24).isActive = true
        b.heightAnchor.constraint(equalToConstant: 20).isActive = true
        styleToggle(b)
        return b
    }

    private func set(_ toggle: NSButton, _ on: Bool) {
        let state: NSControl.StateValue = on ? .on : .off
        guard toggle.state != state else { return }
        toggle.state = state
        Self.styleToggle(toggle)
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

    @objc private func optionsChanged(_ sender: NSButton) {
        Self.styleToggle(sender)
        onQueryChange?(query)
    }

    private func flip(_ toggle: NSButton) {
        toggle.state = toggle.state == .on ? .off : .on
        optionsChanged(toggle)
    }

    @objc private func previousTapped() { onPrevious?() }
    @objc private func nextTapped() { onNext?() }
    @objc private func closeTapped() { onClose?() }
    @objc private func replaceTapped() { onReplace?() }
    @objc private func replaceAllTapped() { onReplaceAll?() }
    @objc private func toggleReplaceTapped() { onToggleReplace?() }

    func controlTextDidChange(_ notification: Notification) {
        if (notification.object as? NSTextField) === replaceField {
            onReplacementChange?(replaceField.stringValue)
        } else {
            onQueryChange?(query)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let inReplace = control === replaceField
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
        case #selector(NSResponder.insertNewline(_:)):
            if inReplace {
                flags.contains(.command) ? onReplaceAll?() : onReplace?()
            } else {
                flags.contains(.shift) ? onPrevious?() : onNext?()
            }
        case #selector(NSResponder.moveUp(_:)) where !inReplace:
            onPrevious?()
        case #selector(NSResponder.moveDown(_:)) where !inReplace:
            onNext?()
        default:
            return false
        }
        return true
    }

    /// The bar's shortcuts while one of its fields has the focus (no menu
    /// item claims ⌘G, and ⌥⌘C would otherwise show the file's changes).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard hasFocus else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        switch (key, flags) {
        case ("g", [.command]): onNext?()
        case ("g", [.command, .shift]): onPrevious?()
        case ("f", [.command]): focusQuery()
        case ("f", [.command, .option]):
            if !disclosure.isHidden {
                if replaceRow.isHidden { onToggleReplace?() }
                DispatchQueue.main.async { [weak self] in self?.focusReplacement() }
            }
        case ("c", [.command, .option]): flip(caseButton)
        case ("w", [.command, .option]): flip(wordButton)
        case ("r", [.command, .option]): flip(regexButton)
        case ("\r", [.command]) where replaceHasFocus: onReplaceAll?()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}
