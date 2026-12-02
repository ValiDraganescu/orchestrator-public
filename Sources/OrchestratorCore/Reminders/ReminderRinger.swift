import AppKit
import Foundation

/// Rings reminders on the Mac itself. The phone is the primary alarm
/// surface, but when the app is running at fire time the user is at the
/// Mac — so we loop an alarm tone, bounce the Dock icon and show a floating
/// panel with what the reminder is about until they press Stop (or Snooze,
/// which rings again in 10 minutes). Polls every second because the
/// store's 60s materialise timer is too coarse for an alarm.
@MainActor
public final class ReminderRinger {
    public static let shared = ReminderRinger()
    public static let snoozeInterval: TimeInterval = 10 * 60

    private weak var store: ReminderStore?
    private var timer: Timer?
    private var sound: NSSound?
    private var panel: NSPanel?
    private var ringing: [ReminderAlert] = []
    private var snoozed: [(at: Date, alert: ReminderAlert)] = []
    private var attention: Int?

    private init() {}

    public func start(store: ReminderStore) {
        self.store = store
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick(now: Date = Date()) {
        var due = store?.takeAlertsDueForRinging(now: now) ?? []
        let woken = snoozed.filter { $0.at <= now }.map(\.alert)
        if !woken.isEmpty {
            snoozed.removeAll { $0.at <= now }
            due.append(contentsOf: woken)
        }
        guard !due.isEmpty else { return }
        ring(due)
    }

    public func ring(_ alerts: [ReminderAlert]) {
        for a in alerts where !ringing.contains(where: { $0.id == a.id }) { ringing.append(a) }
        startTone()
        if attention == nil { attention = NSApp.requestUserAttention(.criticalRequest) }
        showPanel()
    }

    public func stop() {
        ringing.removeAll()
        sound?.stop(); sound = nil
        if let attention { NSApp.cancelUserAttentionRequest(attention) }
        attention = nil
        panel?.orderOut(nil); panel = nil
    }

    public func snooze() {
        let at = Date().addingTimeInterval(Self.snoozeInterval)
        snoozed.append(contentsOf: ringing.map { (at: at, alert: $0) })
        stop()
    }

    // MARK: - Tone

    private func startTone() {
        if let sound, sound.isPlaying { return }
        let s = NSSound(named: "Sosumi") ?? NSSound(named: "Glass")
        s?.loops = true
        s?.volume = 1
        s?.play()
        sound = s
    }

    // MARK: - Panel

    private static let panelWidth: CGFloat = 560
    private static let bg = NSColor(srgbRed: 0x1c/255, green: 0x1f/255, blue: 0x24/255, alpha: 1)
    private static let cardBg = NSColor(srgbRed: 0x28/255, green: 0x2c/255, blue: 0x34/255, alpha: 1)
    private static let insetBg = NSColor(srgbRed: 0x21/255, green: 0x25/255, blue: 0x2b/255, alpha: 1)
    private static let accent = NSColor(srgbRed: 0xf5/255, green: 0x9e/255, blue: 0x0b/255, alpha: 1)
    private static let muted = NSColor(srgbRed: 0x8b/255, green: 0x91/255, blue: 0x9c/255, alpha: 1)
    private static let body = NSColor(srgbRed: 0xb8/255, green: 0xbd/255, blue: 0xc7/255, alpha: 1)

    private func showPanel() {
        let content = makeContent()
        let size = content.fittingSize
        if let panel {
            panel.contentView = content
            panel.setContentSize(size)
            panel.center()
            panel.orderFrontRegardless()
            return
        }
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView],
                        backing: .buffered, defer: false)
        p.title = "Reminder"
        p.titlebarAppearsTransparent = true
        p.titleVisibility = .visible
        p.appearance = NSAppearance(named: .darkAqua)
        p.backgroundColor = Self.bg
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.contentView = content
        p.center()
        p.orderFrontRegardless()
        panel = p
    }

    private func makeContent() -> NSView {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.edgeInsets = NSEdgeInsets(top: 16 + 28, left: 16, bottom: 16, right: 16)
        root.translatesAutoresizingMaskIntoConstraints = false
        root.widthAnchor.constraint(equalToConstant: Self.panelWidth).isActive = true
        for a in ringing { root.addArrangedSubview(card(for: a)) }
        if ringing.count > 1 {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 8
            row.addArrangedSubview(NSView())
            row.addArrangedSubview(button("Snooze all", filled: false, action: #selector(snoozeTapped), height: 30))
            row.addArrangedSubview(button("Stop all", filled: false, accent: true, action: #selector(stopTapped), height: 30))
            row.widthAnchor.constraint(equalToConstant: Self.panelWidth - 32).isActive = true
            root.addArrangedSubview(row)
        }
        panel?.title = ringing.count == 1 ? "Reminder" : "\(ringing.count) reminders"
        return root
    }

    private func card(for a: ReminderAlert) -> NSView {
        let card = NSStackView()
        card.orientation = .vertical
        card.alignment = .leading
        card.spacing = 12
        card.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        card.wantsLayer = true
        card.layer?.backgroundColor = Self.cardBg.cgColor
        card.layer?.cornerRadius = 8
        card.layer?.borderWidth = 0.5
        card.layer?.borderColor = NSColor(white: 0.65, alpha: 0.25).cgColor
        let width = Self.panelWidth - 32
        card.widthAnchor.constraint(equalToConstant: width).isActive = true
        let textWidth = width - 48

        // Header: icon · LEAD · Due …
        let header = NSStackView()
        header.orientation = .horizontal
        header.spacing = 8
        let icon = NSImageView(image: NSImage(systemSymbolName: "alarm.fill", accessibilityDescription: nil)!)
        icon.contentTintColor = Self.accent
        icon.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        header.addArrangedSubview(icon)
        let lead = NSTextField(labelWithString: (a.offset == 0 ? "Now" : ReminderOffset.humanLead(a.offset)).uppercased())
        lead.font = .systemFont(ofSize: 12, weight: .semibold)
        lead.textColor = Self.accent
        header.addArrangedSubview(lead)
        let fmt = DateFormatter()
        fmt.dateFormat = "EEE d MMM, HH:mm"
        let due = NSTextField(labelWithString: "·  Due " + (a.occurrenceDate.map { fmt.string(from: $0) } ?? a.occurrenceAt))
        due.font = .systemFont(ofSize: 12)
        due.textColor = Self.muted
        header.addArrangedSubview(due)
        card.addArrangedSubview(header)

        // Title (links highlighted + clickable).
        let title = Self.linkedText(a.reminderTitle, font: .systemFont(ofSize: 21, weight: .bold),
                                    color: NSColor(white: 0.95, alpha: 1), width: textWidth)
        card.addArrangedSubview(title)

        // Note inset (scrolls past ~7 lines).
        let noteText = (a.note ?? "").components(separatedBy: "\n")
            .filter { !$0.hasPrefix("Due ") }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !noteText.isEmpty {
            let noteFont = NSFont.systemFont(ofSize: 14)
            let inset = NSSize(width: 12, height: 10)
            let note = Self.linkedText(noteText, font: noteFont, color: Self.body,
                                       width: textWidth - inset.width * 2, inset: inset)
            let natural = Self.measuredHeight(noteText, font: noteFont, width: textWidth - inset.width * 2) + inset.height * 2
            let maxH = ceil(noteFont.ascender - noteFont.descender + noteFont.leading) * 14 + inset.height * 2
            let scroll = NSScrollView()
            scroll.drawsBackground = true
            scroll.backgroundColor = Self.insetBg
            scroll.wantsLayer = true
            scroll.layer?.cornerRadius = 5
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            scroll.documentView = note
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.heightAnchor.constraint(equalToConstant: min(natural, maxH)).isActive = true
            scroll.widthAnchor.constraint(equalToConstant: textWidth).isActive = true
            card.addArrangedSubview(scroll)
        }

        // Buttons.
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.addArrangedSubview(NSView())
        let snooze = button("Snooze 10 min", filled: true, action: #selector(snoozeTapped))
        snooze.tag = ringing.firstIndex(where: { $0.id == a.id }) ?? 0
        let stop = button("Stop", filled: true, accent: true, action: #selector(stopOneTapped))
        stop.tag = snooze.tag
        stop.keyEquivalent = "\r"
        row.addArrangedSubview(snooze)
        row.addArrangedSubview(stop)
        row.widthAnchor.constraint(equalToConstant: textWidth).isActive = true
        card.addArrangedSubview(row)
        return card
    }

    private func button(_ title: String, filled: Bool, accent: Bool = false, action: Selector, height: CGFloat = 34) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.cornerRadius = 5
        let fg: NSColor
        if accent && filled {
            b.layer?.backgroundColor = Self.accent.cgColor
            fg = NSColor(srgbRed: 0x1a/255, green: 0x12/255, blue: 0x05/255, alpha: 1)
        } else if filled {
            b.layer?.backgroundColor = NSColor(srgbRed: 0x35/255, green: 0x3a/255, blue: 0x44/255, alpha: 1).cgColor
            fg = NSColor(white: 0.9, alpha: 1)
        } else {
            b.layer?.borderWidth = accent ? 1 : 0.5
            b.layer?.borderColor = (accent ? Self.accent : NSColor(white: 0.65, alpha: 0.25)).cgColor
            fg = accent ? Self.accent : Self.body
        }
        b.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: accent ? .bold : .semibold), .foregroundColor: fg,
        ])
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: height).isActive = true
        b.widthAnchor.constraint(equalToConstant: b.fittingSize.width + (accent && filled ? 52 : 28)).isActive = true
        return b
    }

    private static func measuredHeight(_ text: String, font: NSFont, width: CGFloat) -> CGFloat {
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return ceil(rect.height)
    }

    /// Non-editable text view with URLs highlighted; clicks open the browser
    /// (NSTextView's default `.link` handling → `NSWorkspace.open`).
    private static func linkedText(_ text: String, font: NSFont, color: NSColor, width: CGFloat,
                                   inset: NSSize = .zero) -> LinkedTextView {
        let attr = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        if let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for m in det.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                guard let url = m.url else { continue }
                attr.addAttributes([.link: url, .foregroundColor: accent,
                                    .underlineStyle: NSUnderlineStyle.single.rawValue], range: m.range)
            }
        }
        let h = measuredHeight(text, font: font, width: width) + inset.height * 2
        let tv = LinkedTextView(frame: NSRect(x: 0, y: 0, width: width + inset.width * 2, height: h))
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = inset
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.linkTextAttributes = [.foregroundColor: accent, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
        tv.textStorage?.setAttributedString(attr)
        tv.minSize = NSSize(width: width + inset.width * 2, height: h)
        tv.maxSize = NSSize(width: width + inset.width * 2, height: .greatestFiniteMagnitude)
        tv.autoresizingMask = []
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.widthAnchor.constraint(equalToConstant: width + inset.width * 2).isActive = true
        tv.heightAnchor.constraint(equalToConstant: h).isActive = true
        return tv
    }

    @objc private func stopOneTapped(_ sender: NSButton) {
        guard ringing.indices.contains(sender.tag) else { return stop() }
        ringing.remove(at: sender.tag)
        if ringing.isEmpty { stop() } else { showPanel() }
    }

    @objc private func stopTapped() { stop() }
    @objc private func snoozeTapped(_ sender: NSButton) {
        // Per-card snooze when the button carries a valid index and others
        // are still ringing; otherwise snooze everything.
        guard ringing.count > 1, ringing.indices.contains(sender.tag),
              sender.title != "Snooze all" else { return snooze() }
        let a = ringing.remove(at: sender.tag)
        snoozed.append((at: Date().addingTimeInterval(Self.snoozeInterval), alert: a))
        showPanel()
    }
}

/// NSTextView that reports its laid-out height and opens links in the browser.
final class LinkedTextView: NSTextView {
    var fittingHeight: CGFloat {
        guard let lm = layoutManager, let tc = textContainer else { return 0 }
        lm.ensureLayout(for: tc)
        return ceil(lm.usedRect(for: tc).height) + textContainerInset.height * 2
    }
    override func clicked(onLink link: Any, at charIndex: Int) {
        if let url = link as? URL { NSWorkspace.shared.open(url) }
        else if let s = link as? String, let url = URL(string: s) { NSWorkspace.shared.open(url) }
    }
}
