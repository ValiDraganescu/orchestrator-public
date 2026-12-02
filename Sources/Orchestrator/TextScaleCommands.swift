import AppKit
import OrchestratorUI
import SwiftUI

/// The app-wide text scale: View → Bigger Text (⇧⌘+), Smaller Text (⇧⌘−),
/// Actual Size (⇧⌘0). Persisted in `UserDefaults` (`TextScale.defaultsKey`);
/// every window root applies it with `.appTextScale()`, and views size their
/// text with `.scaledFont(...)` (`OrchestratorUI/TextScale.swift`).
enum AppTextScale {
    static var current: Double {
        let stored = UserDefaults.standard.double(forKey: TextScale.defaultsKey)
        return stored == 0 ? 1 : stored
    }

    static func adjust(by delta: Double) { set(current + delta) }
    static func reset() { set(1) }

    private static func set(_ value: Double) {
        UserDefaults.standard.set(TextScale.clamped(value), forKey: TextScale.defaultsKey)
    }

    private static var keyMonitor: Any?

    /// The menu items show the shortcuts, but ⇧⌘− arrives as "_" and
    /// ⇧⌘= as "+" depending on layout, and a focused terminal would see them
    /// first, so the keys are matched by key code ahead of everything else.
    static func installShortcuts() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard mods == [.command, .shift] else { return event }
            switch Int(event.keyCode) {
            case 24, 69: adjust(by: TextScale.step) // = / keypad +
            case 27, 78: adjust(by: -TextScale.step) // - / keypad -
            case 29, 82: reset() // 0 / keypad 0
            default: return event
            }
            return nil
        }
    }
}

/// View-menu items for the text scale.
struct TextScaleMenuItems: View {
    @AppStorage(TextScale.defaultsKey) private var scale = 1.0

    var body: some View {
        Button("Bigger Text") { AppTextScale.adjust(by: TextScale.step) }
            .keyboardShortcut("+", modifiers: [.command, .shift])
            .disabled(scale >= TextScale.range.upperBound)
        Button("Smaller Text") { AppTextScale.adjust(by: -TextScale.step) }
            .keyboardShortcut("-", modifiers: [.command, .shift])
            .disabled(scale <= TextScale.range.lowerBound)
        Button("Actual Size") { AppTextScale.reset() }
            .keyboardShortcut("0", modifiers: [.command, .shift])
            .disabled(scale == 1)
    }
}

private struct AppTextScaleRoot: ViewModifier {
    @AppStorage(TextScale.defaultsKey) private var scale = 1.0

    func body(content: Content) -> some View {
        content.textScale(CGFloat(scale))
    }
}

extension View {
    /// Apply the persisted app-wide text scale to a window's root view.
    func appTextScale() -> some View { modifier(AppTextScaleRoot()) }
}
