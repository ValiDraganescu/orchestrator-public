import AppKit
import Carbon.HIToolbox
import Combine
import OrchestratorCore
import OrchestratorShared
import SwiftUI

/// The launcher: a panel over everything, opened by a system-wide hotkey
/// (⌘Space), that finds apps and files, calculates and arranges windows.
/// It never activates Orchestrator, so the app in front stays in front
/// and a window layout lands on its window.
@MainActor
final class LauncherController: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = LauncherController()

    let model = LauncherModel()
    /// Hotkey ids macOS refused (another app holds the keys).
    @Published private(set) var refused: Set<String> = []

    private var panel: LauncherPanel?
    private var hotkeys: [GlobalHotkey] = []
    private var keyMonitor: Any?
    private var watchers: Set<AnyCancellable> = []
    private var started = false
    /// The app that was in front when the launcher opened.
    private var targetPID: pid_t?

    private static let launcherHotkeyID: UInt32 = 30
    private static let windowHotkeyBase: UInt32 = 100

    /// Call once at app start.
    func start() {
        guard !started else { return }
        started = true
        LauncherApps.shared.refresh()
        // The first walk of the home folder, a little after launch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            if FeatureSettings.shared.isOn(.launcher) { LauncherFileIndex.shared.refreshIfStale() }
        }
        NotificationCenter.default.publisher(for: LauncherHotkeys.changed)
            .sink { [weak self] _ in self?.registerHotkeys() }
            .store(in: &watchers)
        // Off releases the keys for other apps.
        FeatureSettings.shared.$disabled
            .map { !$0.contains(.launcher) }
            .removeDuplicates()
            .sink { [weak self] on in
                guard let self else { return }
                if on { self.registerHotkeys() } else { self.hotkeys = []; self.hide() }
            }
            .store(in: &watchers)
        if AppFlavor.isLab { listenForLabCommands() }
        // Once the windows are up: ask to open at login, one time.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.askToOpenAtLogin() }
    }

    static let loginAskedKey = "launcherLoginAsked"

    /// The launcher is only there while Orchestrator runs, so the first
    /// launch with it asks to open the app at login. Asked once; the
    /// switch stays in Settings ▸ Launcher. Never in the Lab.
    private func askToOpenAtLogin() {
        guard !AppFlavor.isLab, FeatureSettings.shared.isOn(.launcher),
              !UserDefaults.standard.bool(forKey: Self.loginAskedKey) else { return }
        Task {
            guard await !LoginItem.isOn() else {
                UserDefaults.standard.set(true, forKey: Self.loginAskedKey)
                return
            }
            let alert = NSAlert()
            alert.messageText = "Open Orchestrator when you log in?"
            let keys = LauncherHotkeys.hotkey(LauncherHotkeys.launcherID)?.display ?? "its hotkey"
            alert.informativeText = "The launcher (\(keys)) works only while Orchestrator is running. Opening it at login makes it available right away. You can change this in Settings ▸ Launcher."
            alert.addButton(withTitle: "Open at Login")
            alert.addButton(withTitle: "Not Now")
            let answer: NSApplication.ModalResponse
            if let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0 !== self.panel }) {
                answer = await alert.beginSheetModal(for: window)
            } else {
                answer = alert.runModal()
            }
            UserDefaults.standard.set(true, forKey: Self.loginAskedKey)
            guard answer == .alertFirstButtonReturn else { return }
            if let problem = await LoginItem.set(true) { Log.info("Launcher: login item refused: \(problem)") }
        }
    }

    /// While a hotkey is being recorded in Settings every hotkey is off,
    /// so the keys pressed reach the recorder.
    func setRecording(_ recording: Bool) {
        if recording { hotkeys = [] } else { registerHotkeys() }
    }

    private func registerHotkeys() {
        hotkeys = []
        var failed: Set<String> = []
        guard FeatureSettings.shared.isOn(.launcher) else { refused = []; return }
        let all = LauncherHotkeys.all()
        func add(_ id: String, _ number: UInt32, _ action: @escaping @MainActor () -> Void) {
            guard let key = all[id] else { return }
            if let hotkey = GlobalHotkey(keyCode: UInt32(key.keyCode), modifiers: UInt32(key.modifiers), id: number, allowInLab: true,
                                         onPress: { MainActor.assumeIsolated { action() } }) {
                hotkeys.append(hotkey)
            } else {
                failed.insert(id)
            }
        }
        add(LauncherHotkeys.launcherID, Self.launcherHotkeyID) { [weak self] in self?.toggle() }
        for (index, command) in WindowCommand.allCases.enumerated() {
            add(LauncherHotkeys.id(for: command), Self.windowHotkeyBase + UInt32(index)) { [weak self] in
                self?.run(command, pid: NSWorkspace.shared.frontmostApplication?.processIdentifier)
            }
        }
        refused = failed
    }

    // MARK: Panel

    func toggle() {
        if panel?.isVisible == true { hide() } else { show() }
    }

    func show(takeKeyboard: Bool = true) {
        targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        LauncherApps.shared.refresh { [weak self] in self?.model.recompute() }
        model.reset()
        let p = panel ?? makePanel()
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let size = LauncherView.size
            // A little above the middle, where Spotlight sits.
            p.setFrame(NSRect(x: (visible.midX - size.width / 2).rounded(),
                              y: (visible.minY + (visible.height - size.height) * 0.62).rounded(),
                              width: size.width, height: size.height), display: true)
        }
        if takeKeyboard {
            p.makeKeyAndOrderFront(nil)
        } else {
            p.orderFrontRegardless()
        }
        // The shadow is taken from the first frame drawn; take it again once
        // the rounded content is on screen, so it has no square corners.
        DispatchQueue.main.async { p.invalidateShadow() }
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.handleKey(event) ?? event }
            }
        }
    }

    func hide() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        panel?.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    private func makePanel() -> LauncherPanel {
        let p = LauncherPanel(
            contentRect: NSRect(origin: .zero, size: LauncherView.size),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.isReleasedWhenClosed = false
        p.delegate = self
        let hosting = NSHostingView(rootView: LauncherView(model: model) { [weak self] row, alternate in
            self?.activate(row, alternate: alternate)
        })
        // A borderless window's shadow and its edge follow the content's
        // alpha only when the content is clipped: without this rounded
        // mask the panel showed a thin square outline around the glass.
        let rounded = NSView(frame: NSRect(origin: .zero, size: LauncherView.size))
        rounded.wantsLayer = true
        rounded.layer?.cornerRadius = LauncherView.cornerRadius
        rounded.layer?.cornerCurve = .continuous
        rounded.layer?.masksToBounds = true
        hosting.frame = rounded.bounds
        hosting.autoresizingMask = [.width, .height]
        rounded.addSubview(hosting)
        p.contentView = rounded
        panel = p
        return p
    }

    /// Nil swallows the key.
    private func handleKey(_ event: NSEvent) -> NSEvent? {
        guard let panel, event.window === panel else { return event }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch Int(event.keyCode) {
        case kVK_DownArrow: model.move(1); return nil
        case kVK_UpArrow: model.move(-1); return nil
        case kVK_ANSI_N where flags.contains(.control): model.move(1); return nil
        case kVK_ANSI_P where flags.contains(.control): model.move(-1); return nil
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if let row = model.selectedRow { activate(row, alternate: flags.contains(.command)) }
            return nil
        case kVK_Escape:
            hide()
            return nil
        default:
            return event
        }
    }

    // MARK: Actions

    func activate(_ row: LauncherRow, alternate: Bool) {
        LauncherUsage.record(row.id)
        hide()
        switch row.kind {
        case .calculation(let plain):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(plain, forType: .string)
        case .app(let path):
            let url = URL(fileURLWithPath: path)
            if alternate {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                    if let error { Log.info("Launcher: could not open \(path): \(error.localizedDescription)") }
                }
            }
        case .file(let path, _):
            let url = URL(fileURLWithPath: path)
            if alternate { NSWorkspace.shared.activateFileViewerSelecting([url]) } else { NSWorkspace.shared.open(url) }
        case .window(let command):
            run(command, pid: targetPID)
        }
    }

    /// Arranges the front window of `pid`.
    func run(_ command: WindowCommand, pid: pid_t?) {
        guard FeatureSettings.shared.isOn(.launcher), let pid else { return }
        let screens = WindowMover.screens()
        if pid == getpid() {
            if !moveOwnWindow(command, screens: screens) { NSSound.beep() }
            return
        }
        Task {
            let outcome = await WindowMover.run(command, pid: pid, screens: screens)
            Log.info("Launcher: \(command.rawValue) on pid \(pid): \(outcome)")
            switch outcome {
            case .moved: break
            case .notTrusted: WindowMover.askForTrust()
            case .noWindow, .refused: NSSound.beep()
            }
        }
    }

    /// Our own front window, moved as an `NSWindow` (see `WindowMover.run`).
    private var ownBefore: [Int: (before: CGRect, after: CGRect)] = [:]

    private func moveOwnWindow(_ command: WindowCommand, screens: [CGRect]) -> Bool {
        let candidates = [NSApp.keyWindow, NSApp.mainWindow] + NSApp.orderedWindows.map(Optional.some)
        guard let window = candidates.compactMap({ $0 }).first(where: { $0 !== panel && $0.isVisible && $0.styleMask.contains(.resizable) }),
              let height = NSScreen.screens.first?.frame.height else { return false }
        if command == .toggleFullscreen {
            window.toggleFullScreen(nil)
            return true
        }
        // AppKit's y goes up from the bottom of the main display; the layouts' goes down from its top.
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height) }
        let current = flip(window.frame)
        let number = window.windowNumber
        if command == .restore {
            guard let saved = ownBefore[number] else { return false }
            ownBefore[number] = nil
            window.setFrame(flip(saved.before), display: true)
            return true
        }
        guard let target = WindowLayout.target(command, window: current, screens: screens) else { return false }
        window.setFrame(flip(target), display: true)
        let before = ownBefore[number].flatMap { WindowLayout.near($0.after, current) ? $0.before : nil } ?? current
        ownBefore[number] = (before, flip(window.frame))
        // The minimum size comes back a moment later (SwiftUI's
        // constraints), wider than the layout: then pull it inside.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak window] in
            guard let self, let window else { return }
            if let inside = WindowLayout.pulledInside(flip(window.frame), target: target, screens: screens) {
                window.setFrame(flip(inside), display: true)
            }
            self.ownBefore[number] = (before, flip(window.frame))
        }
        return true
    }

    // MARK: Lab

    /// The Lab can be driven without the keyboard (an agent trying a
    /// change while the user types elsewhere): a distributed notification
    /// `com.orchestrator.launcher.lab` with userInfo `do` = show | hide |
    /// query | activate | window, and `value` (the text, or a command's raw
    /// value with `pid`). `show` here doesn't take the keyboard.
    private func listenForLabCommands() {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.orchestrator.launcher.lab"), object: nil, queue: .main
        ) { [weak self] note in
            let action = note.userInfo?["do"] as? String ?? ""
            let value = note.userInfo?["value"] as? String ?? ""
            let pid = (note.userInfo?["pid"] as? String).flatMap { pid_t($0) }
            MainActor.assumeIsolated {
                guard let self else { return }
                switch action {
                case "show": self.show(takeKeyboard: false)
                case "hide": self.hide()
                case "query": self.model.query = value
                case "move": self.model.move(Int(value) ?? 1)
                case "activate": if let row = self.model.selectedRow { self.activate(row, alternate: false) }
                case "window": if let command = WindowCommand(rawValue: value) { self.run(command, pid: pid) }
                default: break
                }
            }
        }
    }
}

/// Borderless panels refuse the keyboard unless told otherwise.
final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
