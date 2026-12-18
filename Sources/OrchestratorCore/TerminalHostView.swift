import AppKit
import Darwin
import SwiftTerm

/// AppKit/SwiftTerm-only host for a single PTY-backed terminal. Owns the
/// `LocalProcessTerminalView`, the cwd polling, and the drag-and-drop +
/// paste plumbing. Lives in Core because `Session` (a model type)
/// permanently holds one of these per terminal — the view is the PTY in
/// SwiftTerm's design, so it can't sit purely in the V1 view layer.
///
/// The SwiftUI `NSViewRepresentable` wrapper (`TerminalContainer`) and the
/// reparenting `HostingView` stay in V1; this is the bare AppKit class
/// they install.
public final class TerminalHostView: LocalProcessTerminalView {
    public var cwdHandler: ((String) -> Void)?
    /// Told whether a command holds the terminal (its foreground process
    /// group isn't the shell's), checked with the cwd after each output
    /// burst. A plain terminal's pill offers Stop while it's true.
    public var foregroundJobHandler: ((Bool) -> Void)?
    private var lastForegroundJob: Bool?
    /// Fired exactly once on the first PTY data burst after `startProcess`.
    /// `RunSession` uses this to transition `.starting → .running` so the
    /// sidebar status dot flips green only when the child has actually
    /// produced output (not just when the shell PID exists).
    public var firstOutputHandler: (() -> Void)?
    private var firstOutputDelivered: Bool = false

    /// Receives every link the user activates (⌘-click on a URL, an OSC 8
    /// hyperlink, or one of SwiftTerm's implicit path matches such as
    /// `src/foo.ts:19`). Unset → SwiftTerm's default `NSWorkspace.open`.
    ///
    /// `LocalProcessTerminalView` conforms to `TerminalViewDelegate` itself
    /// and takes `requestOpenLink` from the protocol extension's default; a
    /// same-named method on this subclass would never be reached through
    /// the witness table. So `linkRoutingDelegate` sits in `terminalDelegate`
    /// and forwards everything else back to this view unchanged.
    public var linkHandler: ((String) -> Void)?
    private var linkRoutingDelegate: LinkRoutingDelegate?

    private var pollWorkItem: DispatchWorkItem?
    private var lastReportedCwd: String?

    /// Scroll-lock: when the user scrolls up off the bottom, streamed output
    /// must NOT yank the viewport back down — it breaks reading mid-buffer.
    ///
    /// SwiftTerm's `Terminal.scroll()` unconditionally snaps `yDisp` to the
    /// bottom on every new line unless its internal `userScrolling` flag is
    /// set — but that flag is only ever `true` transiently inside a single
    /// `scroll(toPosition:)` call, never while the user is *reading*
    /// scrollback. `userScrolling` is `internal` to the SwiftTerm package,
    /// so we can't keep it set. Instead we counteract the snap: `dataReceived`
    /// re-derives this flag from `scrollPosition` before `super` runs the
    /// parser, records `yDisp`, then restores it afterward. Net effect — the
    /// on-screen content stays perfectly stationary while new lines push in
    /// below the viewport, for any scroll gesture (wheel, keyboard, knob).
    ///
    /// `clearBuffer()` resets it; otherwise `dataReceived` owns it.
    private var scrollLocked = false

    /// Generic PTY-output substring matcher. `dataReceived(slice:)` forwards
    /// every byte burst into this; armed expectations fire their handlers
    /// when their needle first appears in the ANSI-stripped output.
    ///
    /// The host view knows nothing about *what* is matched — the Claude
    /// startup chain (trust / dev-channels / TUI-ready) lives in `Session`,
    /// which arms its expectations through the `expect(text:then:)` wrapper.
    /// When no expectation is armed the registry's `ingest` is a structural
    /// no-op, so idle terminals pay zero ANSI-strip cost on the hot path.
    private let expectations = ExpectationRegistry()

    /// Uptime of the last keystroke into this terminal that hasn't been
    /// answered by PTY output yet — `InputLagMonitor` sets it, the next
    /// `dataReceived` turns it into an echo-latency sample.
    var keystrokeAt: TimeInterval?
    /// Uptime of the user's last keystroke into this terminal (the app's
    /// keyDown monitor in `InputLagMonitor` stamps it). `TypedInbox` waits
    /// while the user is typing before it types a channel message in.
    public internal(set) var lastUserKeystrokeAt: TimeInterval?
    /// Names this terminal in `input-lag.log` lines (the session title).
    public var lagLabelProvider: (() -> String)?
    var lagLabel: String { lagLabelProvider?() ?? "terminal" }

    /// ⌘F find bar state (`TerminalHostView+Find`): created on first use.
    var findBar: TerminalFindBar?
    /// The text the last find step selected, so it isn't mistaken for a
    /// selection the user made.
    var lastFindMatchText: String?
    var findCountWork: DispatchWorkItem?
    /// The buffer as text for counting; dropped on every PTY burst.
    var findSnapshot: TerminalTextSnapshot?
    /// The current query's matches in `findSnapshot`; nil until counted.
    var findMatches: [Position]?
    /// Drops a count that a newer edit overtook.
    var findCountGeneration = 0
    /// Test hook: the bar's counter changed.
    var findSettled: (() -> Void)?
    /// Follows View → Fold Edit Diffs in Terminals (`TerminalHostView+DiffFold`).
    var diffFoldingObserver: NSObjectProtocol?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .string, .tiff, .png])
        installLinkRouting()
        installDiffFolding()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL, .string, .tiff, .png])
        installLinkRouting()
        installDiffFolding()
    }

    deinit {
        if let diffFoldingObserver { NotificationCenter.default.removeObserver(diffFoldingObserver) }
    }

    private func installLinkRouting() {
        let routing = LinkRoutingDelegate(host: self)
        linkRoutingDelegate = routing
        terminalDelegate = routing
    }

    /// Proxy `TerminalViewDelegate`: every callback goes straight back to
    /// the host (which is what `LocalProcessTerminalView` installed before
    /// we replaced it), except `requestOpenLink`, which the host's
    /// `linkHandler` takes when set.
    private final class LinkRoutingDelegate: TerminalViewDelegate {
        unowned let host: TerminalHostView
        init(host: TerminalHostView) { self.host = host }

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            host.sizeChanged(source: source, newCols: newCols, newRows: newRows)
        }
        func setTerminalTitle(source: TerminalView, title: String) {
            host.setTerminalTitle(source: source, title: title)
        }
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
            host.hostCurrentDirectoryUpdate(source: source, directory: directory)
        }
        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            host.send(source: source, data: data)
        }
        func scrolled(source: TerminalView, position: Double) {
            host.scrolled(source: source, position: position)
        }
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            if let handler = host.linkHandler {
                handler(link)
            } else {
                host.requestOpenLink(source: source, link: link, params: params)
            }
        }
        func bell(source: TerminalView) {
            host.bell(source: source)
        }
        func clipboardCopy(source: TerminalView, content: Data) {
            host.clipboardCopy(source: source, content: content)
        }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {
            host.iTermContent(source: source, content: content)
        }
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
            host.rangeChanged(source: source, startY: startY, endY: endY)
        }
    }

    /// Kills the shell AND every process under it (every command typed
    /// into the shell — including `claude` — and whatever those started,
    /// in any process group: `ProcessTree`), then hands off to SwiftTerm's
    /// `terminate()` to close DispatchIO and the master fd. Use this
    /// instead of calling `terminate()` directly.
    ///
    /// Why this exists: SwiftTerm's `terminate()` calls
    /// `kill(shellPid, SIGTERM)` which only signals the shell pid. The
    /// shell normally hands SIGHUP to its job-control children when it
    /// exits, but that path is fragile (zsh's `huponexit` is off by
    /// default; intermediate node processes can intercept). Discovered
    /// after seeing dozens of leaked `claude` processes in Activity
    /// Monitor outliving their host terminals.
    ///
    /// `terminate()` also cancels SwiftTerm's exit monitor, so nothing
    /// would `waitpid` the shell: it is reaped here, or it stays a zombie
    /// of the app.
    ///
    /// We can't override `terminate()` directly because SwiftTerm's method
    /// is `public` rather than `open`.
    public func terminateProcessGroup() {
        let pid = process?.shellPid ?? 0
        signalProcessTree()
        terminate()
        guard pid > 0 else { return }
        for delay in [1.0, 5.0] {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) {
                _ = waitpid(pid, nil, WNOHANG)
            }
        }
    }

    /// SIGTERM the shell's whole process tree, SIGKILL what is left after
    /// 750ms (the shell exits well within it; the grace is for `claude`,
    /// which can take a beat to flush, and stuck node children). Leaves
    /// the PTY and SwiftTerm's exit monitor alone, so the exit is still
    /// reported (`processTerminated`): what a run's Stop needs.
    public func signalProcessTree() {
        let pid = process?.shellPid ?? 0
        if pid > 0 { ProcessTree.terminate(root: pid) }
    }

    // MARK: - Command-key forwarding

    /// Command-modified keystrokes (⌘K, ⌘P, ⌘F, …) are dispatched by AppKit as
    /// *key equivalents* — they walk the main menu and the responder chain via
    /// `performKeyEquivalent(with:)` BEFORE anything reaches `keyDown(with:)`.
    /// SwiftTerm only encodes keystrokes in `keyDown`, so a bare ⌘-combo that
    /// no menu item claims simply evaporates: the menu pass returns `false`,
    /// AppKit's default text-system handling no-ops it, and the running TUI
    /// (Claude Code, fzf, anything using the Kitty keyboard protocol) never
    /// sees the ⌘ event. That's the "cmd+k doesn't reach the terminal" bug.
    ///
    /// Fix: when this terminal is the key window's first responder, intercept
    /// the ⌘ event here — the earliest hook in the dispatch — and send it to
    /// the PTY. If the app negotiated the Kitty keyboard protocol we route the
    /// event through SwiftTerm's own `keyDown` (its `kittyModifiers` maps
    /// `.command` → `.super`); otherwise we hand-encode a CSI-u sequence so
    /// even non-Kitty apps receive it. Returning `true` stops the menu/system
    /// from also acting on the keystroke.
    ///
    /// ⌘F (and ⌘G / ⇧⌘G while it's open) is ours: the terminal's find bar
    /// (`TerminalHostView+Find`).
    ///
    /// We deliberately do NOT intercept the combos the app or AppKit own:
    /// window management (⌘Q/⌘W/⌘N/⌘M/⌘H/⌘`), Settings (⌘,), the tab-switch
    /// shortcuts (⌘1…⌘9), and the standard clipboard/edit combos SwiftTerm
    /// itself binds (⌘C/⌘V/⌘X/⌘A/⌘Z). Those fall through to `super` so menus,
    /// copy/paste, and tab switching keep working.
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Only handle plain ⌘ or ⇧⌘ combos while we're the focused terminal.
        // Events that also carry ⌃ or ⌥ already reach `keyDown` (SwiftTerm's
        // legacy path forwards Control/Meta), so leave those alone.
        let isCommand = flags.contains(.command)
        let hasControlOrOption = flags.contains(.control) || flags.contains(.option)
        guard isCommand, !hasControlOrOption, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }

        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if handleFindKey(key, flags: flags) {
            return true
        }
        if Self.reservedCommandKeys.contains(key) {
            return super.performKeyEquivalent(with: event)
        }

        // When the running app negotiated the Kitty keyboard protocol (Claude
        // Code does), SwiftTerm's own `keyDown` already encodes ⌘ correctly —
        // route the event there so its full encoder (functional keys, repeat,
        // text) runs. Otherwise the legacy `keyDown` path would just no-op the
        // ⌘ combo (it falls through to `interpretKeyEvents`), so we hand-encode
        // a CSI-u sequence — the fixterms/Kitty-legacy form modern TUIs accept.
        if !terminal.keyboardEnhancementFlags.isEmpty {
            keyDown(with: event)
        } else if let csiU = Self.legacyCSIu(for: event, flags: flags) {
            send(csiU)
        } else {
            // No sensible encoding (e.g. a dead key) — let AppKit have it.
            return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// Edit ▸ Find menu items reach the terminal through the responder
    /// chain: route them to our find bar, not SwiftTerm's.
    public override func performFindPanelAction(_ sender: Any?) {
        let action: NSTextFinder.Action? = switch (sender as? NSMenuItem)?.tag {
        case Int(NSFindPanelAction.next.rawValue): .nextMatch
        case Int(NSFindPanelAction.previous.rawValue): .previousMatch
        default: .showFindInterface
        }
        handleFindMenu(action)
    }

    public override func performTextFinderAction(_ sender: Any?) {
        handleFindMenu((sender as? NSMenuItem).flatMap { NSTextFinder.Action(rawValue: $0.tag) })
    }

    /// Encode a ⌘ (optionally ⇧⌘) keystroke as a CSI-u sequence:
    /// `ESC [ <codepoint> ; <modifiers> u`, where the modifier mask is the
    /// Kitty/fixterms convention (1 + bitfield: shift=1, alt=2, ctrl=4,
    /// super=8). For ⌘K this yields `ESC [ 107 ; 9 u`. Returns nil for keys
    /// without a stable base codepoint (function keys, etc.) so the caller can
    /// fall back to AppKit.
    private static func legacyCSIu(for event: NSEvent, flags: NSEvent.ModifierFlags) -> [UInt8]? {
        guard let base = event.charactersIgnoringModifiers,
              let scalar = base.unicodeScalars.first,
              scalar.value >= 0x20, scalar.value < 0x7F else { return nil }

        var mod = 1
        if flags.contains(.shift) { mod += 1 }
        if flags.contains(.option) { mod += 2 }
        if flags.contains(.control) { mod += 4 }
        if flags.contains(.command) { mod += 8 }

        // Use the unshifted base codepoint so the receiver sees the physical
        // key (⇧⌘K reports `k` + shift bit, not `K`).
        let code = base.lowercased().unicodeScalars.first.map { Int($0.value) } ?? Int(scalar.value)
        return Array("\u{1b}[\(code);\(mod)u".utf8)
    }

    /// ⌘-combos that must NOT be forwarded to the PTY — the app, AppKit, or
    /// SwiftTerm's own clipboard bindings own them. Matched against
    /// `charactersIgnoringModifiers` (lowercased), so this is layout-stable.
    private static let reservedCommandKeys: Set<String> = [
        "q",        // Quit
        "w",        // Close window
        "n",        // New window
        "m",        // Minimize
        "h",        // Hide
        "`",        // Cycle windows
        ",",        // Settings (Cmd-,)
        "1", "2", "3", "4", "5", "6", "7", "8", "9", // Tab switch (⌘1…⌘9 follow the user's tab order)
        "c", "v", "x", // Clipboard — SwiftTerm binds copy/paste/cut
        "a",        // Select all
        "z",        // Undo (and ⇧⌘Z redo)
    ]

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropOperation(for: sender)
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropOperation(for: sender)
    }

    public override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropOperation(for: sender) != []
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], !urls.isEmpty {
            let joined = urls.map { Self.shellQuote($0.path) }.joined(separator: " ")
            pasteAsText(joined)
            return true
        }
        if let imagePath = Self.writeImageToTempFile(from: pb) {
            pasteAsText(Self.shellQuote(imagePath))
            return true
        }
        if let text = pb.string(forType: .string) {
            pasteAsText(text)
            return true
        }
        return false
    }

    /// Drop gate for terminals that are mounted but not visible. The app
    /// keeps every tab's screen mounted in a ZStack (opacity 0 + SwiftUI
    /// `allowsHitTesting(false)`), but AppKit routes drag-and-drop by NSView
    /// geometry and ignores SwiftUI hit-testing — so the Assistant's
    /// terminal (topmost in the view tree) swallowed drops meant for a
    /// project terminal underneath it. The owning tab flips this.
    public var acceptsDrops = true

    private func dropOperation(for sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsDrops else { return [] }
        let types = sender.draggingPasteboard.types ?? []
        if types.contains(.fileURL) || types.contains(.string) ||
           types.contains(.tiff) || types.contains(.png) {
            return .copy
        }
        return []
    }

    private func pasteAsText(_ text: String) {
        let bracketed = getTerminal().bracketedPasteMode
        if bracketed {
            send(data: EscapeSequences.bracketedPasteStart[0...])
        }
        send(txt: text)
        if bracketed {
            send(data: EscapeSequences.bracketedPasteEnd[0...])
        }
    }

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func writeImageToTempFile(from pb: NSPasteboard) -> String? {
        let pngData: Data?
        if let data = pb.data(forType: .png) {
            pngData = data
        } else if let tiff = pb.data(forType: .tiff),
                  let rep = NSBitmapImageRep(data: tiff) {
            pngData = rep.representation(using: .png, properties: [:])
        } else {
            pngData = nil
        }
        guard let data = pngData else { return nil }
        let name = "orchestrator-drop-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).png"
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(name)
        do {
            try data.write(to: url)
            return url.path
        } catch {
            Log.info("drop: failed to write image to temp file: \(error)")
            return nil
        }
    }

    public override func dataReceived(slice: ArraySlice<UInt8>) {
        // Scroll-lock counteraction. SwiftTerm delivers `dataReceived` on the
        // main queue and `super` runs the parser synchronously, so capturing
        // `yDisp` before/after is race-free.
        //
        // The lock is re-derived here from `scrollPosition` *before* `super`
        // runs the bottom-snap — at that point the viewport still reflects
        // wherever the user left it (mouse wheel, keyboard page-scroll, or
        // the scroller knob alike), so this single check covers every way
        // of scrolling without overriding each one. When locked, `super`
        // snaps `yDisp` to the new bottom; we put it back so the user's view
        // stays pinned to the same content while new lines stream in below.
        scrollLocked = canScroll && scrollPosition < 0.999
        // A buffer row, not a display row: folded diffs shift display rows.
        let preDisp = scrollLocked ? getTerminal().buffer.yDisp : 0
        InputLagMonitor.shared.ptyBurst(bytes: slice.count, keystrokeAt: keystrokeAt, label: self.lagLabel)
        keystrokeAt = nil
        let parseStart = ProcessInfo.processInfo.systemUptime
        super.dataReceived(slice: slice)
        InputLagMonitor.shared.ptyProcessed(ms: (ProcessInfo.processInfo.systemUptime - parseStart) * 1000, label: self.lagLabel)
        if scrollLocked, getTerminal().buffer.yDisp != preDisp {
            scrollTo(row: getTerminal().displayRow(forBufferRow: preDisp), notifyAccessibility: false)
        }
        // Forward the raw burst into the matcher. `ingest` is a structural
        // no-op when nothing is armed, so this costs nothing on idle
        // terminals; the scan runs on whatever thread SwiftTerm delivered
        // the burst on. Handler invocation is marshalled to the main queue
        // inside `expect(...)` — the registry itself is Dispatch-free.
        expectations.ingest(slice)
        findOutputArrived()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduleCwdPoll()
            if !self.firstOutputDelivered, let handler = self.firstOutputHandler {
                self.firstOutputDelivered = true
                handler()
            }
        }
    }

    /// Arm a substring expectation against this terminal's PTY output. The
    /// handler fires the first time `text` appears in the ANSI-stripped
    /// output that arrives *after* this call (fresh-only — no backward
    /// scan). The handler runs on the main queue and returns `.done` to
    /// auto-cancel or `.continue` to stay armed.
    @discardableResult
    public func expect(text: String,
                       then handler: @escaping () -> ExpectationResult) -> ExpectationToken {
        // The registry needs the handler's `ExpectationResult` synchronously
        // (it decides `.done`/`.continue` inside `scan`). SwiftTerm delivers
        // `dataReceived` — and therefore `ingest` and the scan — on the main
        // queue in our configuration (`LocalProcess` defaults to
        // `DispatchQueue.main`), so the handler is already on main and runs
        // inline. The `Thread.isMainThread` guard keeps the contract honest
        // if SwiftTerm is ever reconfigured with a background delivery queue:
        // in that case we hop synchronously so the handler still runs on
        // main and its result is still returned to the registry.
        expectations.register(text: text) {
            if Thread.isMainThread {
                return handler()
            } else {
                return DispatchQueue.main.sync(execute: handler)
            }
        }
    }

    /// Cancel a single armed expectation by its token. A stale token
    /// (already fired, or already cancelled) is a harmless no-op.
    public func cancelExpect(_ token: ExpectationToken) {
        expectations.cancel(token)
    }

    /// Cancel every armed expectation and free the matcher's buffer.
    /// Called by `Session` on `terminate()` and at the top of
    /// `scheduleClaudeStartup` so a closed-then-reused host view never
    /// fires a stale matcher against a new process's output.
    public func cancelAllExpect() {
        expectations.cancelAll()
    }

    private func scheduleCwdPoll() {
        pollWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.pollCwd() }
        pollWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80), execute: item)
    }

    public func pollCwd() {
        let pid = process?.shellPid ?? 0
        guard pid > 0 else { return }
        pollForegroundJob(shellPid: pid)
        guard let newCwd = Self.cwd(of: pid) else { return }
        guard newCwd != lastReportedCwd else { return }
        lastReportedCwd = newCwd
        cwdHandler?(newCwd)
    }

    /// The PTY's foreground process group, or nil when it can't be read.
    private var foregroundProcessGroup: pid_t? {
        guard let fd = process?.childfd, fd >= 0 else { return nil }
        let pgid = tcgetpgrp(fd)
        return pgid > 0 ? pgid : nil
    }

    private func pollForegroundJob(shellPid: pid_t) {
        guard let handler = foregroundJobHandler else { return }
        let busy = foregroundProcessGroup.map { $0 != shellPid } ?? false
        guard busy != lastForegroundJob else { return }
        lastForegroundJob = busy
        handler(busy)
    }

    /// Sends SIGINT to the command holding the terminal, as ⌃C would, even
    /// when it reads the keyboard raw. No-op while the shell itself has it.
    public func interruptForegroundJob() {
        let shellPid = process?.shellPid ?? 0
        guard shellPid > 0, let pgid = foregroundProcessGroup, pgid != shellPid else { return }
        killpg(pgid, SIGINT)
    }

    private static func cwd(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        let result = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size)
        guard result == size else { return nil }
        return withUnsafePointer(to: &info.pvi_cdir.vip_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                let s = String(cString: $0)
                return s.isEmpty ? nil : s
            }
        }
    }

    public func configureAppearance() {
        do {
            try setUseMetal(false)
        } catch {
            Log.info("configureAppearance: disabling Metal failed: \(error)")
        }
        wantsLayer = true
        applyPalette()
        caretColor = .systemGreen
        getTerminal().setCursorStyle(.steadyBlock)
        font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        // SwiftTerm defaults to 500 lines of scrollback — a streaming agent
        // blows past that in seconds. A deeper buffer also keeps the
        // scroll-lock exact: while the buffer has room, a locked viewport
        // stays pinned by row index (see `dataReceived`); once the buffer is
        // full, trimmed lines would drift locked content upward. 50k lines
        // makes that edge rare without a meaningful memory cost.
        getTerminal().changeScrollback(50_000)
    }

    /// Whether the installed colors are the dark set (nil before the first
    /// install), so an appearance change that keeps the same set is free.
    private var paletteIsDark: Bool?

    /// Install `TerminalPalette`'s colors for this view's appearance
    /// (light or dark, following the window).
    public func applyPalette() {
        let dark = TerminalPalette.isDark(effectiveAppearance)
        guard dark != paletteIsDark else { return }
        paletteIsDark = dark
        let bg = TerminalPalette.background(dark: dark)
        nativeForegroundColor = TerminalPalette.foreground(dark: dark)
        nativeBackgroundColor = bg
        installColors(TerminalPalette.ansi(dark: dark))
        minimumContrast = TerminalPalette.minimumContrast(dark: dark)
        layer?.backgroundColor = bg.cgColor
        needsDisplay = true
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyPalette()
    }

    /// Feed programmatic input into the PTY (an agent's brief, a typed
    /// inbox message). Text goes
    /// through bracketed paste when the app enabled it (multi-line safe
    /// for TUIs); the submit CR is sent OUTSIDE the bracket so Enter
    /// registers as a keypress, not pasted content. CR not LF — TUIs
    /// expect CR for Enter. No-op on the process side when no shell is
    /// running (LocalProcess.send guards on `running`).
    public func feedInput(_ text: String, submit: Bool) {
        if !text.isEmpty { pasteAsText(text) }
        if submit { send(txt: "\r") }
    }

    public func clearBuffer() {
        // A clear wipes scrollback — there's nothing left to hold the
        // viewport on, so release the lock and let output auto-follow again.
        scrollLocked = false
        feed(text: "\u{1b}[3J\u{1b}[H\u{1b}[2J")
        findOutputArrived()
        let ctrlL: [UInt8] = [0x0C]
        send(source: self, data: ctrlL[...])
    }
}
