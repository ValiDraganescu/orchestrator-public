import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The book on a checked agent's tab (feature `homework-check`, D13): shown exactly while the
/// check is on, static, its tooltip saying why. The ownership comes from `HomeworkTabStates`
/// (read off main); the override from the session this view observes, so Off or Always On in
/// the menu shows at once.
struct HomeworkTabSymbol: View {
    @ObservedObject var session: TerminalSession
    @EnvironmentObject private var tabs: HomeworkTabStates

    var body: some View {
        if session.isClaudeTerminal, !session.isExternal {
            let state = tabs.state(of: session.id, project: session.projectID, override: session.homeworkCheck)
            if state.isOn {
                Image(systemName: "book")
                    .scaledFont(.system(size: 10, weight: .medium))
                    .foregroundStyle(AppShellTokens.selectedInk)
                    .help(state.reason)
                    .accessibilityLabel(state.reason)
            }
        }
    }
}

/// "Homework Check ▸" in an agent's menu: Automatic (with what it means now), Always On, Off,
/// and Show Nudges, which opens the Knowledge tool window ▸ Analytics on this agent's nudges.
struct HomeworkCheckMenu: View {
    @ObservedObject var session: TerminalSession
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var tabs: HomeworkTabStates
    @EnvironmentObject private var docs: ProjectDocsStore
    @EnvironmentObject private var state: AppState

    var body: some View {
        if session.isClaudeTerminal, !session.isExternal {
            let line = tabs.state(of: session.id, project: session.projectID, override: .automatic).automaticLine
            Menu("Homework Check") {
                item(.automatic, "Automatic")
                // A context menu draws only a label's first text, so what Automatic means now is
                // an item of its own under it, greyed.
                Button(line) {}
                    .disabled(true)
                item(.alwaysOn, "Always On")
                item(.off, "Off")
                Divider()
                Button("Show Nudges") { HomeworkNudgesLink.show(session, store: store, docs: docs, state: state) }
                    .help("Knowledge \u{25B8} Analytics \u{25B8} Nudges in the ribbon, this agent's")
            }
        }
    }

    @ViewBuilder
    private func item(_ mode: HomeworkCheckOverride, _ title: String) -> some View {
        Button { store.setHomeworkCheck(mode, for: session) } label: {
            if session.homeworkCheck == mode {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}

/// Show Nudges: the agent's project's Knowledge tool window, on Analytics, on the Nudges table
/// narrowed to the agent. Both navigations are the project's own (`ProjectDocsNavigation`, the
/// project's selection), so leaving and coming back lands there again.
@MainActor
enum HomeworkNudgesLink {
    static func show(_ session: TerminalSession, store: TerminalStore, docs: ProjectDocsStore, state: AppState) {
        guard let root = store.findRoot(session.projectID) else { return }
        docs.navigation(for: root.id).showAnalyticsNudges(of: KnowledgeAnalyticsAgent(session: session.id, name: session.displayTitle))
        if state.selectedRootID != root.id { state.selectRoot(root.id, store: store) }
        state.selectLibraryItem(.knowledge(projectPath: root.cwd))
    }
}
