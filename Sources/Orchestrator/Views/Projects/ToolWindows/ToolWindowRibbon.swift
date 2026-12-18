import AppKit
import OrchestratorCore
import OrchestratorDatabases
import OrchestratorProjectDocs
import OrchestratorSecurity
import OrchestratorUI
import SwiftUI

/// The column at the right edge of the Projects content pane, as in
/// JetBrains IDEs: a vertical glass capsule (floating chrome), always shown,
/// whatever the selection. Every icon opens its tool window in the one panel
/// beside it (`ToolWindowArea`); a second click collapses it. Top to bottom,
/// with a rule between the groups:
///
/// - the agent's Issues, when an agent is selected;
/// - the project's pages: Features, Knowledge, Project tree (git projects; the tree
///   when the profile names its module), Artifacts (git projects), System
///   Prompt, Security, Databases;
/// - the Treemap (⌥⌘T).
///
/// The open one sits on a lifted platter.
struct ToolWindowRibbon: View {
    /// The selected agent, whose Issues the ribbon offers; nil = none.
    let agent: TerminalSession?
    @Binding var openRaw: String
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(spacing: AppShellTokens.paddingXS) {
            if let agent {
                AgentRibbonButtons(session: agent, openRaw: $openRaw)
                RibbonRule()
            }
            if let root = state.currentRoot {
                LibraryRibbonButtons(root: root, openRaw: $openRaw)
                RibbonRule()
            }
            ToolWindowButton(window: .treemap, openRaw: $openRaw)
        }
        .padding(.vertical, AppShellTokens.paddingXS)
        .padding(.horizontal, 3)
        .glassEffect(.regular.interactive(), in: Capsule())
    }
}

private struct RibbonRule: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.12))
            .frame(width: 18, height: 1)
    }
}

/// One tool window's icon: opens it in the panel, or collapses it.
private struct ToolWindowButton: View {
    let window: ToolWindow
    @Binding var openRaw: String
    var badge = 0
    var badgeColor: Color = .accentColor

    var body: some View {
        let isOpen = openRaw == window.rawValue
        RibbonButton(symbol: window.symbol, title: window.title,
                     shortcut: window.shortcut.map { $0.character.uppercased() },
                     isOpen: isOpen, badge: badge, badgeColor: badgeColor) {
            openRaw = isOpen ? "" : window.rawValue
        }
    }
}

/// The agent's tool windows; observes the agent for the badges.
private struct AgentRibbonButtons: View {
    @ObservedObject var session: TerminalSession
    @Binding var openRaw: String

    var body: some View {
        ToolWindowButton(window: .issues, openRaw: $openRaw,
                         badge: session.trackedIssues.filter { $0.status != .done }.count)
    }
}

/// The project's pages. The docs pages show for git projects only (they
/// live on a git branch), the Project tree only when the profile names its
/// module (`ProjectTreeProbe` keeps that flag current off main).
private struct LibraryRibbonButtons: View {
    @ObservedObject var root: RootProject
    @Binding var openRaw: String
    @EnvironmentObject private var security: SecurityStore
    @EnvironmentObject private var databases: DatabaseExplorerStore
    @EnvironmentObject private var trees: ProjectTreeStore

    var body: some View {
        Group {
            ForEach(ToolWindow.allCases.filter { $0.group == .library }) { window in
                if ToolWindowAvailability.shows(window, root: root, hasAgent: false, trees: trees) {
                    button(window)
                }
            }
        }
        .background {
            if root.isGitRepo { ProjectTreeProbe(projectID: root.id) }
        }
    }

    @ViewBuilder
    private func button(_ window: ToolWindow) -> some View {
        switch window {
        case .systemPrompt:
            ToolWindowButton(window: window, openRaw: $openRaw)
                .contextMenu {
                    Button("Reveal in Finder") {
                        let url = URL(fileURLWithPath: PromptExtension.path(projectRoot: root.cwd))
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
        case .security:
            ToolWindowButton(window: window, openRaw: $openRaw, badge: securitySummary.open, badgeColor: securityColor)
                .contextMenu {
                    Button("Rescan") {
                        let projectID = root.id
                        let checkouts = [root.cwd] + root.linkedWorktrees.map(\.path)
                        Task {
                            for checkout in checkouts {
                                await security.rescan(projectID: projectID, checkout: checkout)
                            }
                        }
                    }
                }
        case .databases:
            ToolWindowButton(window: window, openRaw: $openRaw, badge: databasesWaiting, badgeColor: Color.orange.asText)
        default:
            ToolWindowButton(window: window, openRaw: $openRaw)
        }
    }

    private var securitySummary: SecuritySummary {
        security.projectSummaries[root.id] ?? .empty
    }

    private var securityColor: Color {
        let summary = securitySummary
        return summary.kev > 0 ? SecurityColors.kev : SecurityColors.severity(summary.worstSeverity)
    }

    /// Open Inbox items and write approvals waiting for the operator.
    private var databasesWaiting: Int {
        (databases.inbox[root.id]?.count ?? 0) + (databases.pendingApprovals[root.id]?.count ?? 0)
    }
}

/// Whether a tool window can show for a project: Issues needs an agent, the
/// docs pages a git project, the Project tree its module. A window that can't
/// show stays the open one (app-wide) and shows again where it can.
@MainActor
enum ToolWindowAvailability {
    static func shows(_ window: ToolWindow, root: RootProject, hasAgent: Bool, trees: ProjectTreeStore) -> Bool {
        switch window {
        case .issues: return hasAgent
        case .features, .knowledge, .artifacts: return root.isGitRepo
        case .projectTree: return root.isGitRepo && trees.hasModule(root.id)
        case .systemPrompt, .security, .databases, .treemap: return true
        }
    }
}

struct RibbonButton: View {
    let symbol: String
    let title: String
    /// The letter of its ⌥⌘ shortcut, for the tooltip; nil = none.
    let shortcut: String?
    let isOpen: Bool
    let badge: Int
    var badgeColor: Color = .accentColor
    let action: () -> Void
    @State private var hovering = false

    init(symbol: String, title: String, shortcut: String?, isOpen: Bool, badge: Int,
         badgeColor: Color = .accentColor, action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.shortcut = shortcut
        self.isOpen = isOpen
        self.badge = badge
        self.badgeColor = badgeColor
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .scaledFont(.system(size: 13))
                .foregroundStyle(isOpen ? AppShellTokens.selectedInk : AppShellTokens.secondaryInk)
                .frame(width: 28, height: 28)
                .segmentHighlight(isSelected: isOpen, hovering: hovering)
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text(badge > 99 ? "99+" : "\(badge)")
                            .scaledFont(.system(size: 8, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3)
                            .frame(minWidth: 13, minHeight: 13)
                            .background(Capsule().fill(badgeColor))
                            .offset(x: 3, y: -3)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(shortcut.map { "\(title) (\u{2325}\u{2318}\($0))" } ?? title)
        .accessibilityLabel(title)
    }
}
