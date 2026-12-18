import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// Top-level tabs shown along the bottom of the window. 
/// `AppTab`: one button per case, switched via `AppTabsBar`.
enum AppTab: String, CaseIterable, Identifiable, Hashable {
    case projects
    case servers
    case passwords
    case assistant
    case notes
    case pullRequests = "pull_requests"
    case security
    case audio
    case weather
    case wallpaper
    case video

    var id: String { rawValue }

    /// The feature this tab is (Settings ▸ Features switches it off).
    var feature: AppFeature { AppFeature(rawValue: rawValue) ?? .projects }

    var icon: String {
        switch self {
        case .projects: return "folder"
        case .servers: return "globe"
        case .passwords: return "lock.shield"
        case .assistant: return "sparkles"
        case .notes: return "note.text"
        case .pullRequests: return "arrow.triangle.pull"
        case .security: return "shield"
        case .audio: return "music.note.list"
        case .weather: return "cloud.sun"
        case .wallpaper: return "water.waves"
        case .video: return "film"
        }
    }

    var label: String {
        switch self {
        case .projects: return "Projects"
        case .servers: return "Servers"
        case .passwords: return "Passwords"
        case .assistant: return "Assistant"
        case .notes: return "Notes"
        case .pullRequests: return "Pull Requests"
        case .security: return "Security"
        case .audio: return "Audio"
        case .weather: return "Weather"
        case .wallpaper: return "Wallpaper"
        case .video: return "Video"
        }
    }

    // Default visual order = declaration order: Projects, Servers, Passwords, Assistant, Notes, Pull Requests, Security, Audio, Weather, Wallpaper, Video (Lab only).
    // The user can drag tabs into another order (`AppState.tabOrder`);
    // ⌘1…⌘9 follow whatever order is on screen.

    /// `badge` is the strip's count text (Security: open findings across
    /// projects), nil for none.
    func shellItem(badge: String? = nil) -> AppShellTabItem<AppTab> {
        AppShellTabItem(tab: self, label: label, icon: icon, badge: badge)
    }
}
