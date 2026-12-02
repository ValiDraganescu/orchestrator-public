import Foundation
import SwiftUI
import OrchestratorUI

/// Components / pages shown in the **Sandbox** tab's sidebar. Each
/// maps to a detail view in `SandboxDetail` — the gallery of
/// `OrchestratorUI` components lives under Sandbox so the Projects
/// tab can carry the realistic project-list mockup.
enum DesignSection: String, CaseIterable, Identifiable {
    case layout
    case runConfig
    case buttons
    case typography
    case colors

    var id: String { rawValue }

    var label: String {
        switch self {
        case .layout: return "Layout"
        case .runConfig: return "Run Config Toolbar"
        case .buttons: return "Buttons"
        case .typography: return "Typography"
        case .colors: return "Colors"
        }
    }

    var icon: String {
        switch self {
        case .layout: return "rectangle.split.3x1"
        case .runConfig: return "play.rectangle"
        case .buttons: return "rectangle.and.hand.point.up.left"
        case .typography: return "textformat"
        case .colors: return "paintpalette"
        }
    }
}

/// Mock project shown in the **Projects** tab's sidebar. Driven by a
/// fixed list (`MockProject.all`) so the showcase always renders the
/// same content. Selection drives a placeholder detail view.
struct MockProject: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let icon: RunConfigIcon
    /// Cross-project unread surface: messages waiting in any of this
    /// project's team-agent inboxes. Shown as a badge on the project
    /// row so the user knows another project's worker has something
    /// for them while they're focused elsewhere.
    let unreadCount: Int

    static let all: [MockProject] = [
        MockProject(
            id: "orchestrator",
            name: "orchestrator",
            subtitle: "Native macOS terminal tree + MCP host",
            icon: .badge(letter: "O", color: Color(red: 0.65, green: 0.20, blue: 0.20)),
            unreadCount: 3
        ),
        MockProject(
            id: "design-lab",
            name: "design-lab",
            subtitle: "OrchestratorUI dogfood app",
            icon: .badge(letter: "D", color: Color(red: 0.20, green: 0.45, blue: 0.70)),
            unreadCount: 0
        ),
        MockProject(
            id: "web-dashboard",
            name: "web-dashboard",
            subtitle: "Next.js admin console",
            icon: .badge(letter: "W", color: Color(red: 0.20, green: 0.55, blue: 0.35)),
            unreadCount: 1
        ),
        MockProject(
            id: "ingest-pipeline",
            name: "ingest-pipeline",
            subtitle: "Python ETL workers + cron",
            icon: .badge(letter: "I", color: Color(red: 0.60, green: 0.45, blue: 0.10)),
            unreadCount: 0
        ),
        MockProject(
            id: "mobile-client",
            name: "mobile-client",
            subtitle: "iOS + Android shared core",
            icon: .badge(letter: "M", color: Color(red: 0.45, green: 0.25, blue: 0.60)),
            unreadCount: 7
        ),
        MockProject(
            id: "auth-service",
            name: "auth-service",
            subtitle: "Go microservice + Postgres",
            icon: .badge(letter: "A", color: Color(red: 0.20, green: 0.50, blue: 0.55)),
            unreadCount: 0
        ),
        MockProject(
            id: "ml-experiments",
            name: "ml-experiments",
            subtitle: "Jupyter + W&B tracking",
            icon: .badge(letter: "ML", color: Color(red: 0.55, green: 0.30, blue: 0.45)),
            unreadCount: 0
        )
    ]
}

/// Bottom-bar tabs. Each is a separate end-user surface being
/// designed in DesignLab:
/// - **Projects** — proposed Orchestrator sidebar redesign.
/// - **Passwords** — integrated password manager redesign.
/// - **Sandbox** — component gallery for OrchestratorUI primitives.
enum DesignTab: String, CaseIterable, Identifiable, Hashable {
    case singleSidebar
    case agents
    case projects
    case passwords
    case sandbox

    var id: String { rawValue }

    var label: String {
        switch self {
        case .singleSidebar: return "Projects v2"
        case .agents: return "Agents"
        case .projects: return "Projects"
        case .passwords: return "Passwords"
        case .sandbox: return "Sandbox"
        }
    }

    var icon: String {
        switch self {
        case .singleSidebar: return "sidebar.left"
        case .agents: return "person.2.badge.gearshape"
        case .projects: return "folder"
        case .passwords: return "key.horizontal"
        case .sandbox: return "wand.and.stars"
        }
    }

    var shellItem: AppShellTabItem<DesignTab> {
        AppShellTabItem(tab: self, label: label, icon: icon)
    }
}

@MainActor
final class DesignLabState: ObservableObject {
    @Published var section: DesignSection = .layout
    @Published var tab: DesignTab = .agents
    @Published var selectedProject: MockProject.ID? = MockProject.all.first?.id
    /// Demo selection for the `RunConfigToolbar` mounted in the title
    /// bar. Tracking it on the global state object keeps the toolbar
    /// stable across tab switches.
    @Published var runConfigSelection: String? = "dev"
    @Published var runConfigLastAction: String = "—"
    /// Single-sidebar prototype (Projects v2 tab). Views observe it directly.
    let singleSidebar = SingleSidebarModel()
    /// Claude + Grok agents prototype (Agents tab).
    let mixedAgents = MixedAgentsModel()

    // MARK: Password Manager mock state

    @Published var vaultSelection: VaultSidebarSelection = .all
    @Published var selectedEntryID: MockPasswordEntry.ID? = nil
    @Published var passwordSearch: String = ""
    /// Seconds remaining until auto-lock. The mockup ticks this down
    /// every second so the toolbar pill animates.
    @Published var autoLockRemaining: Int = 4 * 60 + 32
}
