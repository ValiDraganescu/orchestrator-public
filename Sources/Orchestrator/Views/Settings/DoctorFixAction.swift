import AppKit
import OrchestratorCore
import SwiftUI

/// What the fix button of a doctor row does, derived from the check's
/// `fix` string by the conventions in `DoctorFix`: a Settings tab opens,
/// a URL opens, anything else is a command copied to the clipboard. The
/// pane never runs an installer.
enum DoctorFixAction: Equatable {
    case openSettings(SettingsTab, label: String)
    case openURL(URL, label: String)
    case copyCommand(String)

    static func from(fix: String?) -> DoctorFixAction? {
        guard let fix = fix?.trimmingCharacters(in: .whitespacesAndNewlines), !fix.isEmpty else { return nil }
        if fix.hasPrefix("Settings → ") {
            let name = String(fix.dropFirst("Settings → ".count))
            let tab: SettingsTab
            switch name.lowercased() {
            case "iphone": tab = .iphone
            case "extension": tab = .browserExtension
            case "narration": tab = .narration
            case "notifications": tab = .notifications
            case "claude profiles": tab = .claudeProfiles
            case "grok profiles": tab = .grokProfiles
            default: return .copyCommand(fix)
            }
            return .openSettings(tab, label: "Open \(name)")
        }
        if let url = URL(string: fix), let scheme = url.scheme?.lowercased(),
           ["http", "https", "x-apple.systempreferences"].contains(scheme), !fix.contains(" ") {
            let label = scheme == "x-apple.systempreferences" ? "Open System Settings" : "Open page"
            return .openURL(url, label: label)
        }
        return .copyCommand(fix)
    }

    var label: String {
        switch self {
        case .openSettings(_, let label), .openURL(_, let label): return label
        case .copyCommand: return "Copy fix"
        }
    }

    var systemImage: String {
        switch self {
        case .openSettings: return "gearshape"
        case .openURL: return "arrow.up.right.square"
        case .copyCommand: return "doc.on.doc"
        }
    }

    /// Performs the action. `selectTab` lands the Settings window on a tab
    /// (the pane passes its own binding, so no window juggling).
    func perform(selectTab: (SettingsTab) -> Void) {
        switch self {
        case .openSettings(let tab, _):
            selectTab(tab)
        case .openURL(let url, _):
            NSWorkspace.shared.open(url)
        case .copyCommand(let command):
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(command, forType: .string)
        }
    }
}
