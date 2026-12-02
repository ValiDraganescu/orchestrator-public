import AppKit
import SwiftUI

/// View → Appearance: System, Light or Dark for the whole app, without
/// changing the Mac's. Persisted in `UserDefaults` (`appearance`); System
/// (no value) follows macOS. Every surface is a semantic or light / dark
/// color (`OrchestratorUI/CLAUDE.md`), so the window, the glass, the
/// terminal palette and the editor all follow `NSApp.appearance`.
/// The Lab has its own defaults domain, so it can sit in the other one
/// beside the daily driver (`docs/architecture/lab.md`).
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let key = "appearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    static var current: AppAppearance {
        UserDefaults.standard.string(forKey: key).flatMap(AppAppearance.init(rawValue:)) ?? .system
    }

    @MainActor
    static func apply(_ appearance: AppAppearance = current) {
        switch appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// The View-menu picker.
struct AppearanceMenu: View {
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.system.rawValue

    var body: some View {
        Picker("Appearance", selection: $appearance) {
            ForEach(AppAppearance.allCases) { Text($0.title).tag($0.rawValue) }
        }
        .onChange(of: appearance) { _, value in
            AppAppearance.apply(AppAppearance(rawValue: value) ?? .system)
        }
    }
}
