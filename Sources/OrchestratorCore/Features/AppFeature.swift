import Combine
import Foundation
import OrchestratorShared

/// A part of the app the user can switch off (Settings ▸ Features, and the
/// welcome tour on the first launch). Projects is the core and stays on.
///
/// Off means: a tab feature's tab leaves the dock and the ⌘-number shortcuts,
/// its global hotkey does nothing, and its background work is not started
/// (Security's feeds). Nothing the feature stored is deleted, so switching it
/// back on finds everything where it was.
public enum AppFeature: String, CaseIterable, Identifiable, Sendable {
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
    /// Videos edited by an agent. Being designed: the Lab only (`isAvailable`).
    case video
    /// The launcher (⌘Space): apps, files, a calculator, window layouts.
    case launcher
    /// Dictation into any app (⌥Space): on-device speech to text.
    case dictation
    /// Agents read their end-of-turn summary aloud: on-device text to speech.
    case narration

    public var id: String { rawValue }

    /// Projects can't be switched off.
    public var isRequired: Bool { self == .projects }

    /// In this build at all. False reads as off everywhere and is never stored.
    public var isAvailable: Bool { self != .video || AppFlavor.isLab }

    /// The dock tab this feature is, nil for the two voice features.
    public var tab: AppTab? { AppTab(rawValue: rawValue) }

    public var title: String {
        switch self {
        case .launcher: return "Launcher"
        case .dictation: return "Dictation"
        case .narration: return "Narration"
        default: return tab?.label ?? rawValue
        }
    }

    public var icon: String {
        switch self {
        case .launcher: return "command"
        case .dictation: return "mic"
        case .narration: return "speaker.wave.2"
        default: return tab?.icon ?? "square"
        }
    }

    /// One line for Settings ▸ Features and the tour's summary.
    public var summary: String {
        switch self {
        case .projects: return "Terminals and agents per project, worktrees, the file viewer and the project's tool windows."
        case .servers: return "The local servers running on this Mac, and https names for them."
        case .passwords: return "An encrypted vault on this Mac, synced with your iPhone over Wi-Fi."
        case .assistant: return "A personal agent with its own home, reminders and voice."
        case .notes: return "Notes you type or dictate, with screenshots, saved as Markdown."
        case .pullRequests: return "Review a GitHub pull request with an agent, then post the review."
        case .security: return "Known vulnerabilities and outdated dependencies across your projects."
        case .audio: return "A player for audio and video, with YouTube downloads."
        case .weather: return "The forecast for your places, over painted scenes."
        case .wallpaper: return "A live wallpaper on every desktop: particles, nebulae, Lenia, a sea floor."
        case .video: return "Tell an agent what a video should be; watch it and its timeline while the agent works."
        case .launcher: return "Open apps and files, calculate and arrange windows from any app with ⌘Space."
        case .dictation: return "Speak into any app with ⌥Space. Runs on this Mac."
        case .narration: return "Agents read their summary aloud when a turn ends. Runs on this Mac."
        }
    }

    /// The Doctor checks (`DoctorCheck.id`) the tour shows for this feature.
    public var doctorCheckIDs: [String] {
        switch self {
        case .projects: return ["cli.git", "cli.claude", "cli.grok", "cli.node"]
        case .audio: return ["cli.helpers"]
        case .video: return ["cli.git", "cli.claude", "cli.helpers", "models.parakeet-tdt"]
        case .pullRequests: return ["cli.gh"]
        case .servers: return ["system.local-https"]
        case .launcher: return ["system.accessibility"]
        case .dictation: return ["system.microphone", "system.accessibility"]
        default: return []
        }
    }
}

/// Which features are on. Stored as the set that is OFF (`disabledFeatures`
/// in `UserDefaults`), so a feature added by a later build starts on.
@MainActor
public final class FeatureSettings: ObservableObject {
    public static let shared = FeatureSettings()

    nonisolated static let storageKey = "disabledFeatures"
    nonisolated static let tourSeenKey = "welcomeTourSeen"

    @Published public private(set) var disabled: Set<AppFeature>

    private init() {
        disabled = Self.storedDisabled()
    }

    public func isOn(_ feature: AppFeature) -> Bool { feature.isAvailable && !disabled.contains(feature) }

    public func set(_ feature: AppFeature, on: Bool) {
        guard !feature.isRequired, isOn(feature) != on else { return }
        var next = disabled
        if on { next.remove(feature) } else { next.insert(feature) }
        UserDefaults.standard.set(next.map(\.rawValue).sorted(), forKey: Self.storageKey)
        disabled = next
    }

    /// The same answer off the main actor (the narrator, hotkey handlers).
    public nonisolated static func isOn(_ feature: AppFeature) -> Bool {
        feature.isAvailable && !storedDisabled().contains(feature)
    }

    private nonisolated static func storedDisabled() -> Set<AppFeature> {
        let raw = UserDefaults.standard.stringArray(forKey: storageKey) ?? []
        return Set(raw.compactMap(AppFeature.init(rawValue:))).filter { !$0.isRequired }
    }

    // MARK: Welcome tour

    /// False until the tour was finished or skipped once.
    public nonisolated static var tourSeen: Bool {
        get { UserDefaults.standard.bool(forKey: tourSeenKey) }
        set { UserDefaults.standard.set(newValue, forKey: tourSeenKey) }
    }
}

/// The on-device voice models the tour offers to download, and whether this
/// Mac can run them. They run on the Neural Engine: Apple silicon only.
public enum VoiceModels {
    public static var machineIsCompatible: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    public struct Model: Identifiable, Sendable, Hashable {
        public let id: String
        public let name: String
        public let role: String
        public let approxSize: String
        /// Folder under FluidAudio's models directory.
        public let folder: String
        public let feature: AppFeature
        /// A text-to-speech model: FluidAudio keeps those in
        /// `~/.cache/fluidaudio/Models`, not beside the speech models.
        public var isVoice = false
    }

    public static let all: [Model] = [
        Model(id: "parakeet-eou", name: "Parakeet EOU 120M", role: "hears you live as you speak", approxSize: "210 MB",
              folder: "parakeet-eou-streaming", feature: .dictation),
        Model(id: "parakeet-tdt", name: "Parakeet TDT 0.6B", role: "polishes the finished sentence", approxSize: "450 MB",
              folder: "parakeet-tdt-0.6b-v2", feature: .dictation),
        Model(id: "kokoro", name: "Kokoro 82M", role: "the voice agents speak with", approxSize: "100 MB",
              folder: "kokoro-82m-coreml/ANE", feature: .narration, isVoice: true),
    ]

    public static func isDownloaded(_ model: Model) -> Bool {
        let base = model.isVoice ? DoctorModelChecks.fluidAudioVoiceModelsDir : DoctorModelChecks.fluidAudioModelsDir
        let path = "\(base)/\(model.folder)"
        return DoctorProbe.isDirectory(path) && DoctorProbe.directorySize(path) >= DoctorModelChecks.minimumPlausibleBytes
    }
}
