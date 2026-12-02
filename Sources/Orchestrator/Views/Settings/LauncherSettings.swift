import AppKit
import Carbon.HIToolbox
import OrchestratorCore
import OrchestratorShared
import OrchestratorUI
import SwiftUI

/// Settings ▸ Launcher: the key that opens it, the Accessibility
/// permission window layouts need, and a hotkey per layout.
struct LauncherSettings: View {
    @ObservedObject private var launcher = LauncherController.shared
    @ObservedObject private var features = FeatureSettings.shared
    @State private var trusted = WindowMover.isTrusted
    /// Bumped when a hotkey changes, to read them again.
    @State private var tick = 0
    @State private var opensAtLogin = false
    @State private var loginProblem: String?

    var body: some View {
        Form {
            if !features.isOn(.launcher) {
                Section {
                    Text("The launcher is off. Switch it on in Features.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                row(title: "Open the Launcher", icon: "command", id: LauncherHotkeys.launcherID)
            } footer: {
                Text("Search apps and files, type a calculation, or pick a window layout. If the key does nothing, another app holds it: free it there (Spotlight: System Settings ▸ Keyboard ▸ Keyboard Shortcuts ▸ Spotlight).")
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Open Orchestrator at Login", isOn: Binding(get: { opensAtLogin }, set: { on in
                    opensAtLogin = on
                    Task {
                        loginProblem = await LoginItem.set(on)
                        opensAtLogin = await LoginItem.isOn()
                    }
                }))
                .disabled(AppFlavor.isLab)
                if let loginProblem {
                    Text(loginProblem).scaledFont(.caption).foregroundStyle(.orange)
                }
            } footer: {
                Text(AppFlavor.isLab
                     ? "Not in the Lab: only the installed Orchestrator opens at login."
                     : "The launcher works only while Orchestrator is running. macOS lists it under System Settings ▸ General ▸ Login Items.")
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Label(trusted ? "Orchestrator may move windows" : "Orchestrator may not move windows yet",
                          systemImage: trusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(trusted ? Color.green : Color.orange)
                    Spacer()
                    if !trusted {
                        Button("Allow…") { WindowMover.askForTrust() }
                    }
                }
            } header: {
                Text("Accessibility")
            } footer: {
                Text("Window layouts move other apps' windows, which macOS allows only to apps listed in System Settings ▸ Privacy & Security ▸ Accessibility.")
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                ForEach(WindowCommand.allCases) { command in
                    row(title: command.title, icon: command.icon, id: LauncherHotkeys.id(for: command))
                }
            } header: {
                Text("Window Layouts")
            } footer: {
                Text("Every layout is in the launcher. A hotkey runs it on the front window from any app. Left Half and Right Half pressed again give two thirds, then one third.")
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: LauncherHotkeys.changed)) { _ in tick += 1 }
        .task { opensAtLogin = await LoginItem.isOn() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            trusted = WindowMover.isTrusted
            Task { opensAtLogin = await LoginItem.isOn() }
        }
    }

    private func row(title: String, icon: String, id: String) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            if launcher.refused.contains(id) {
                Text("Taken by another app")
                    .scaledFont(.caption)
                    .foregroundStyle(.orange)
            }
            HotkeyRecorder(id: id, tick: tick)
        }
    }
}

/// A button that shows a hotkey and records a new one: click, press the
/// keys. Esc cancels, ⌫ removes the hotkey.
struct HotkeyRecorder: View {
    let id: String
    let tick: Int
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        let current = LauncherHotkeys.hotkey(id)
        Button {
            if recording { stop() } else { start() }
        } label: {
            Text(recording ? "Press Keys…" : (current?.display ?? "Record Hotkey"))
                .scaledFont(.system(size: 12, weight: current == nil || recording ? .regular : .semibold))
                .foregroundStyle(current == nil && !recording ? Color.secondary : Color.primary)
                .frame(minWidth: 96)
        }
        .help("Click, then press the keys. Esc cancels, Delete removes the hotkey.")
        .onDisappear { if recording { stop() } }
    }

    private func start() {
        recording = true
        LauncherController.shared.setRecording(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = Int(event.keyCode)
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if code == kVK_Escape, flags.intersection([.command, .control, .option, .shift]).isEmpty {
                stop()
                return nil
            }
            if code == kVK_Delete || code == kVK_ForwardDelete, flags.intersection([.command, .control, .option]).isEmpty {
                LauncherHotkeys.set(nil, for: id)
                stop()
                return nil
            }
            // A plain letter is not a hotkey: it would take the key from every app.
            let isFunctionKey = HotkeyDisplay.functionKeys[code] != nil
            guard isFunctionKey || !flags.intersection([.command, .control, .option]).isEmpty else {
                NSSound.beep()
                return nil
            }
            var carbon = 0
            if flags.contains(.command) { carbon |= cmdKey }
            if flags.contains(.shift) { carbon |= shiftKey }
            if flags.contains(.option) { carbon |= optionKey }
            if flags.contains(.control) { carbon |= controlKey }
            LauncherHotkeys.set(LauncherHotkey(keyCode: code, modifiers: carbon, display: HotkeyDisplay.string(event)), for: id)
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        LauncherController.shared.setRecording(false)
    }
}

/// A key press as the menus write it: "⌃⌥←".
enum HotkeyDisplay {
    static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
    ]
    static let named: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]

    static func string(_ event: NSEvent) -> String {
        let flags = event.modifierFlags
        var out = ""
        if flags.contains(.control) { out += "⌃" }
        if flags.contains(.option) { out += "⌥" }
        if flags.contains(.shift) { out += "⇧" }
        if flags.contains(.command) { out += "⌘" }
        let code = Int(event.keyCode)
        let key = functionKeys[code] ?? named[code] ?? (event.charactersIgnoringModifiers ?? "").uppercased()
        return out + (key.isEmpty ? "Key \(code)" : key)
    }
}
