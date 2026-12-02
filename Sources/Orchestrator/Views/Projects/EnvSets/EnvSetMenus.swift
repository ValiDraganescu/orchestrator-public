import OrchestratorCore
import SwiftUI

/// "Environment ▸" on a project: which env set new terminals start with,
/// plus the manage sheet. Part of `ProjectActionsMenuItems`.
struct ProjectEnvSetMenu: View {
    @ObservedObject var root: RootProject
    @ObservedObject var state: AppState
    @EnvironmentObject private var store: TerminalStore

    var body: some View {
        Menu("Environment") {
            item(nil, title: "None")
            if !root.envSets.isEmpty { Divider() }
            ForEach(root.envSets) { set in
                item(set.id, title: set.name)
            }
            Divider()
            Button("Manage Environment Sets\u{2026}") {
                state.currentTab = .projects
                state.envSetsTarget = root
            }
        }
    }

    @ViewBuilder
    private func item(_ id: UUID?, title: String) -> some View {
        Button {
            store.setActiveEnvSet(id, for: root)
        } label: {
            if root.activeEnvSetID == id {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}

/// "Environment ▸" on one terminal or agent: switch only that one. A
/// running terminal restarts with the new variables (an agent resumes its
/// conversation).
struct SessionEnvSetMenu: View {
    @ObservedObject var session: TerminalSession
    @EnvironmentObject private var store: TerminalStore

    var body: some View {
        if !session.isExternal, let root = store.findRoot(session.projectID), !root.envSets.isEmpty {
            let changed = store.envSetValuesChanged(of: session)
            Menu(session.isRunning ? (changed ? "Restart with Environment (values changed)" : "Restart with Environment") : "Environment") {
                if changed {
                    Button("Restart to Pick Up the Changed Values") { store.restartWithCurrentEnvSet(session) }
                    Divider()
                }
                item(.none, title: "None")
                Divider()
                ForEach(root.envSets) { set in
                    item(.set(set.id), title: set.name)
                }
            }
        }
    }

    @ViewBuilder
    private func item(_ choice: EnvSetChoice, title: String) -> some View {
        Button {
            store.switchEnvSet(of: session, to: choice)
        } label: {
            if session.envSetChoice == choice {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}

/// Capsule naming a project's active env set (picker rows).
struct EnvSetBadge: View {
    @ObservedObject var root: RootProject

    var body: some View {
        if let set = root.envSet(root.activeEnvSetID) {
            label(set.name)
                .help("New terminals in this project start with the \u{201C}\(set.name)\u{201D} environment")
        }
    }

    private func label(_ name: String) -> some View {
        HStack(spacing: 2) {
            Image(systemName: "key.fill").scaledFont(.system(size: 8))
            Text(name).scaledFont(.system(size: 10, weight: .medium)).lineLimit(1)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(Capsule().fill(Color.green.opacity(0.16)))
        .foregroundStyle(Color.secondary)
    }
}
