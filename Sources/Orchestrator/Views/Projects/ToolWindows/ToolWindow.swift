import OrchestratorCore
import SwiftUI

/// A tool window of the ribbon at the right of the Projects content pane (as
/// in JetBrains IDEs): an icon on the ribbon, a resizable panel beside the
/// selection when open, one width for all. Every icon opens in that one place: the agent's
/// Issues, the project's pages and the treemap. Which one is open belongs to the
/// place (`AppState.openToolWindow`: each terminal, run and empty checkout of a
/// project has its own); the panel's width is app-wide (`@AppStorage`).
enum ToolWindow: String, CaseIterable, Identifiable {
    /// The selected agent's tracked issues (`TrackedIssues/`).
    case issues
    /// The project docs (git projects).
    case features, knowledge, projectTree
    /// The project's artifacts: pages over their own SQLite data, in the docs folder.
    case artifacts
    /// The project's other pages.
    case systemPrompt, security, databases
    /// The project's files as a treemap.
    case treemap

    var id: String { rawValue }

    /// The ribbon's groups, top to bottom, with a rule between them.
    enum Group { case agent, library, view }

    var group: Group {
        switch self {
        case .issues: return .agent
        case .features, .knowledge, .projectTree, .artifacts, .systemPrompt, .security, .databases: return .library
        case .treemap: return .view
        }
    }

    var title: String {
        switch self {
        case .issues: return "Issues"
        case .features: return "Features"
        case .knowledge: return "Knowledge"
        case .projectTree: return "Project tree"
        case .artifacts: return "Artifacts"
        case .systemPrompt: return "System Prompt"
        case .security: return "Security"
        case .databases: return "Databases"
        case .treemap: return "Treemap"
        }
    }

    var symbol: String {
        switch self {
        case .issues: return "exclamationmark.bubble"
        case .features: return "square.stack.3d.up"
        case .knowledge: return "book.closed"
        case .projectTree: return "list.bullet.indent"
        case .artifacts: return "macwindow"
        case .systemPrompt: return "text.alignleft"
        case .security: return "shield"
        case .databases: return "cylinder.split.1x2"
        case .treemap: return "rectangle.3.group"
        }
    }

    /// The View menu's ⌥⌘ shortcut, for the windows that have one.
    var shortcut: KeyEquivalent? {
        switch self {
        case .issues: return "i"
        case .treemap: return "t"
        default: return nil
        }
    }

    /// A project docs page: needs the docs (a git project).
    var isDocs: Bool { self == .features || self == .knowledge || self == .projectTree }

    /// Every panel's width until the grip moves it; one width for all, so
    /// switching windows never resizes the panel.
    static let defaultWidth: Double = 420

    static let minWidth: CGFloat = 220

    /// The project page this window shows (`LibraryDetailRouter`); nil for Issues and the treemap.
    func libraryItem(projectPath: String) -> LibrarySelection? {
        switch self {
        case .features: return .features(projectPath: projectPath)
        case .knowledge: return .knowledge(projectPath: projectPath)
        case .projectTree: return .projectTree(projectPath: projectPath)
        case .systemPrompt: return .systemPrompt(projectPath: projectPath)
        case .security: return .security(projectPath: projectPath)
        case .databases: return .databases(projectPath: projectPath)
        case .issues, .treemap, .artifacts: return nil
        }
    }

    init(_ item: LibrarySelection) {
        switch item {
        case .features: self = .features
        case .knowledge: self = .knowledge
        case .projectTree: self = .projectTree
        case .systemPrompt: self = .systemPrompt
        case .security: self = .security
        case .databases: self = .databases
        }
    }

    /// `@AppStorage` key of the one panel width, shared by every window.
    static let widthKey = "toolWindow.width"

    /// The saved panel width: the shared one, else the Issues width saved
    /// before every window shared one (2026-12-08), else the default.
    static var savedWidth: Double {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: widthKey) as? Double
            ?? defaults.object(forKey: "toolWindow.width.issues") as? Double
            ?? defaultWidth
    }
}
