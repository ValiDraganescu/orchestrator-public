import SwiftUI

/// Top-level "app" exposed by the tabs strip along the bottom of the
/// window. Each case is one button in `AppTabsBar`.
///
/// Persisted as the raw string value via `TerminalStore.currentTab`. New
/// cases must keep their existing `rawValue` stable so older `state.json`
/// files keep decoding.
public enum AppTab: String, Codable, CaseIterable, Identifiable {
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

    public var id: String { rawValue }

    /// SF Symbol used in the tab strip.
    public var icon: String {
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

    /// Tooltip + accessibility label shown on hover.
    public var label: String {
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
}
