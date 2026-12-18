import CoreGraphics
import OrchestratorCore

/// One page of a feature in the welcome tour: a screenshot, the part of it
/// to zoom into, and two lines of text.
struct WelcomePage: Hashable {
    var title: String
    var body: String
    /// File in the bundle's `Welcome` folder (`WelcomeArt`).
    var image: String
    /// The part of the picture the slide zooms into, in unit coordinates
    /// (origin top left). The whole picture: `CGRect(x: 0, y: 0, width: 1, height: 1)`.
    var focus: CGRect

    init(_ title: String, _ body: String, image: String, focus: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) {
        self.title = title
        self.body = body
        self.image = image
        self.focus = focus
    }
}

/// A slide of the tour.
enum WelcomeSlide: Hashable, Identifiable {
    case intro
    /// Page `index` of the feature's pages.
    case feature(AppFeature, index: Int)
    /// The command line tools the features that are on need.
    case tools
    /// The on-device voice models: download now, later, or never.
    case voice
    case finish

    var id: String {
        switch self {
        case .intro: return "intro"
        case .feature(let feature, let index): return "\(feature.rawValue)-\(index)"
        case .tools: return "tools"
        case .voice: return "voice"
        case .finish: return "finish"
        }
    }
}

enum WelcomeDeck {
    /// The tour's order: the tabs as the dock shows them, then the launcher and the two voice features.
    static let features: [AppFeature] = [.projects, .assistant, .notes, .pullRequests, .security, .passwords,
                                         .servers, .audio, .weather, .wallpaper, .launcher, .dictation, .narration]

    /// Every slide for the features as they are now. A feature that is off
    /// keeps only its first page (the one with the switch), so it can be
    /// turned on again without going back to the start.
    static func slides(disabled: Set<AppFeature>) -> [WelcomeSlide] {
        var slides: [WelcomeSlide] = [.intro]
        for feature in features {
            let count = disabled.contains(feature) ? 1 : pages(for: feature).count
            slides += (0..<count).map { .feature(feature, index: $0) }
        }
        slides.append(.tools)
        if !disabled.contains(.dictation) || !disabled.contains(.narration) { slides.append(.voice) }
        slides.append(.finish)
        return slides
    }

    static func pages(for feature: AppFeature) -> [WelcomePage] {
        switch feature {
        case .projects:
            return [
                WelcomePage("A workspace per project", "Every project keeps its own terminals and agents. Switch project and come back: you land on the agent you left.",
                            image: "projects", focus: CGRect(x: 0, y: 0, width: 1, height: 1)),
                WelcomePage("Agents side by side", "Start Claude Code or Grok Build in a tab. Agents of one project can message each other and hand work over.",
                            image: "projects", focus: CGRect(x: 0.36, y: 0.0, width: 0.64, height: 0.42)),
                WelcomePage("Worktrees without the ceremony", "Give an agent its own branch and folder in one click, then merge and clean up from the same place.",
                            image: "projects", focus: CGRect(x: 0.0, y: 0.04, width: 0.42, height: 0.36)),
                WelcomePage("Files, diffs and the ribbon", "Read and edit files beside the terminal. The ribbon at the right opens the project's features, knowledge base, artifacts, security and databases beside it.",
                            image: "projects", focus: CGRect(x: 0.0, y: 0.5, width: 0.42, height: 0.44)),
            ]
        case .assistant:
            return [
                WelcomePage("An agent of your own", "The Assistant lives outside your projects, in its own home. Ask it anything, by keyboard or by voice.",
                            image: "assistant"),
                WelcomePage("Reminders that reach your phone", "It keeps reminders and can ring an alarm on a paired iPhone.",
                            image: "assistant", focus: CGRect(x: 0.2, y: 0.25, width: 0.6, height: 0.5)),
            ]
        case .notes:
            return [
                WelcomePage("Notes you can dictate", "Type, or press ⇧⌥Space anywhere and talk. Screenshots you take while speaking land in the note where you said them.",
                            image: "notes"),
                WelcomePage("Plain Markdown", "Each note is a Markdown file in a folder you choose, with its pictures beside it.",
                            image: "notes", focus: CGRect(x: 0.32, y: 0.05, width: 0.68, height: 0.6)),
            ]
        case .pullRequests:
            return [
                WelcomePage("Review pull requests with an agent", "Pick a pull request: an agent checks it out in a worktree, reads it, runs it and files its findings.",
                            image: "pull-requests"),
                WelcomePage("You decide what is posted", "Go through the findings beside the diff, keep the ones you agree with, then post one review to GitHub.",
                            image: "pull-requests", focus: CGRect(x: 0.0, y: 0.1, width: 0.6, height: 0.6)),
            ]
        case .security:
            return [
                WelcomePage("Known vulnerabilities, per project", "The lockfiles of your projects are checked against the CVE, KEV and OSV feeds. New findings arrive as notifications.",
                            image: "security"),
                WelcomePage("Outdated dependencies", "See what is behind its newest release and let an agent do the upgrade.",
                            image: "security", focus: CGRect(x: 0.36, y: 0.14, width: 0.64, height: 0.42)),
            ]
        case .passwords:
            return [
                WelcomePage("A vault on this Mac", "Logins, notes and files, encrypted with your master password. Nothing goes to a server.",
                            image: "passwords"),
                WelcomePage("Synced with your iPhone", "Pair the iPhone app once: the two sync straight to each other on the same Wi-Fi.",
                            image: "passwords", focus: CGRect(x: 0.3, y: 0.1, width: 0.7, height: 0.6)),
            ]
        case .servers:
            return [
                WelcomePage("What is running on this Mac", "Every local server with its port, its process and the project it belongs to. Stop one or open it in the browser.",
                            image: "servers"),
            ]
        case .audio:
            return [
                WelcomePage("A player that stays out of the way", "Audio and video in one playlist, with the media keys. It keeps playing while you work in another tab.",
                            image: "audio"),
            ]
        case .weather:
            return [
                WelcomePage("The forecast, painted", "Your places over a painting of the season, with the live weather moving on top.",
                            image: "weather"),
            ]
        case .wallpaper:
            return [
                WelcomePage("A wallpaper that moves", "Particle flows, nebulae, Lenia creatures or a sea floor on every desktop, drawn by a helper that slows down when windows cover it. It stays off until you switch it on in its tab.",
                            image: "wallpaper"),
            ]
        // Lab only for now, so not in `features`.
        case .video: return []
        case .launcher:
            return [
                WelcomePage("One key for apps, files and windows", "Press ⌘Space in any app: open an app or a file, type a calculation, or snap the front window to a half, a third or a corner. Each layout can have its own hotkey.",
                            image: "launcher"),
            ]
        case .dictation:
            return [
                WelcomePage("Speak into any app", "Hold the thought, press ⌥Space, talk. The text is typed where your cursor is. Speech is recognised on this Mac: nothing is sent anywhere.",
                            image: "dictation"),
            ]
        case .narration:
            return [
                WelcomePage("Hear when an agent is done", "When an agent ends its turn it can read its summary aloud, so you can look away. The voice is made on this Mac.",
                            image: "narration"),
            ]
        }
    }
}
