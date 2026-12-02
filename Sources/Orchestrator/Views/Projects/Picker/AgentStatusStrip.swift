import SwiftUI
import OrchestratorCore

/// What a set of agents is doing: one Team-row glyph per state with its
/// count — waiting for you, working, waiting on background work, done.
/// The project picker feeds it every agent in the project (all
/// worktrees), the worktree picker one checkout's agents.
struct AgentStatusStrip: View {
    let summary: AgentActivitySummary

    var body: some View {
        if !summary.isEmpty {
            HStack(spacing: 6) {
                segment(.needsInput(reason: ""), summary.waiting)
                segment(.working, summary.working)
                segment(.background(tasks: []), summary.background)
                segment(.finished, summary.finished)
            }
            .help(summary.help)
        }
    }

    @ViewBuilder
    private func segment(_ activity: AgentActivity, _ count: Int) -> some View {
        if count > 0 {
            HStack(spacing: 2) {
                AgentActivityBadge(activity: activity, since: nil, onSelectedRow: false)
                    .allowsHitTesting(false)
                Text("\(count)")
                    .scaledFont(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(activity.needsInput ? Color.orange : Color.secondary)
            }
        }
    }
}

/// A project's agents across every checkout. With no agent state at all,
/// a green dot says a terminal is still running.
struct ProjectActivityBadge: View {
    @ObservedObject var root: RootProject

    var body: some View {
        let summary = AgentActivitySummary(root.claudeAgents)
        if !summary.isEmpty {
            AgentStatusStrip(summary: summary)
        } else if anySessionRunning(in: root.children) {
            Circle().fill(Color.green).frame(width: 6, height: 6)
                .help("Project has a running terminal")
        }
    }
}

/// Per-state counts over running agents. Body-safe: reads cached session
/// state only.
@MainActor
struct AgentActivitySummary {
    var waiting = 0
    var working = 0
    var background = 0
    var finished = 0

    init(_ agents: [TerminalSession]) {
        for agent in agents where agent.isRunning {
            switch agent.activity {
            case .needsInput: waiting += 1
            case .working: working += 1
            case .background: background += 1
            case .finished: finished += 1
            case .none: break
            }
        }
    }

    var isEmpty: Bool { waiting + working + background + finished == 0 }

    var help: String {
        [
            waiting > 0 ? "\(waiting) waiting for you" : nil,
            working > 0 ? "\(working) working" : nil,
            background > 0 ? "\(background) waiting on background work" : nil,
            finished > 0 ? "\(finished) done" : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }
}
