import SwiftUI
import OrchestratorUI

/// Which coding agent runs in a Team terminal.
enum AgentEngine: String, CaseIterable, Identifiable, Hashable {
    case claude, grok

    var id: String { rawValue }

    var label: String {
        switch self {
        case .claude: return "Claude Code"
        case .grok: return "Grok Build"
        }
    }

    var shortLabel: String {
        switch self {
        case .claude: return "Claude"
        case .grok: return "Grok"
        }
    }

    var models: [String] {
        switch self {
        case .claude: return ["default", "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"]
        case .grok: return ["grok-4.7", "grok-4.7-build-fast", "grok-4.6"]
        }
    }

    var efforts: [String] {
        switch self {
        case .claude: return ["default", "low", "medium", "high", "xhigh", "max"]
        case .grok: return ["default", "low", "medium", "high", "xhigh"]
        }
    }

    /// Accent for engine chips (Claude's brand orange).
    var tint: Color {
        switch self {
        case .claude: return Color(red: 0xD9 / 255.0, green: 0x77 / 255.0, blue: 0x57 / 255.0)
        case .grok: return Color(white: 0.85)
        }
    }

    var mark: AgentEngineMark { self == .claude ? .claude : .grok }
}

/// Whether an engine can start an agent in this project: CLI installed
/// (`ClaudeBinary` / `GrokBinary` resolve) and the project's profile for
/// that engine logged in. The prototype toggles these by hand.
struct EngineAvailability: Hashable {
    var installed = true
    var loggedIn = true
    var isAvailable: Bool { installed && loggedIn }
}

struct MixedAgent: Identifiable, Hashable {
    let id: String
    var name: String
    var engine: AgentEngine
    var model: String
    var effort: String = "default"
    var preset: String? = nil
    var worktree: String? = nil
    var activity: MockActivity = .none
    var unread: Int = 0
    /// Messages waiting to be typed into a Grok prompt (no push channel).
    var queued: Int = 0
    var sessionID: String = UUID().uuidString.lowercased()
}

/// What the spawn sheet edits.
struct AgentSpawnDraft {
    var engine: AgentEngine = .grok
    var name = ""
    var preset: String? = nil
    var model = "grok-4.7"
    var effort = "default"
    var worktree: String? = nil
    var prompt = ""
}

@MainActor
final class MixedAgentsModel: ObservableObject {
    @Published var agents: [MixedAgent] = [
        MixedAgent(id: "orchestrator", name: "orchestrator", engine: .claude, model: "claude-opus-5-5",
                   effort: "high", activity: .working),
        MixedAgent(id: "grok-research", name: "grok-research", engine: .grok, model: "grok-4.7",
                   effort: "high", activity: .working, queued: 2),
        MixedAgent(id: "monetization", name: "monetization", engine: .claude, model: "claude-sonnet-5-5",
                   activity: .finished, unread: 1),
        MixedAgent(id: "grok-fast", name: "perf-sweep", engine: .grok, model: "grok-4.7-build-fast",
                   preset: "orc-worker", worktree: "perf", activity: .needsInput("Approve: rm -rf .build")),
        MixedAgent(id: "marketing", name: "marketing", engine: .claude, model: "claude-sonnet-5-5"),
        MixedAgent(id: "grok-idle", name: "x-trends", engine: .grok, model: "grok-4.6", activity: .finished),
    ]
    @Published var selection: MixedAgent.ID? = "grok-research"
    @Published var availability: [AgentEngine: EngineAvailability] = [.claude: .init(), .grok: .init()]
    /// Project's account per engine (`CLAUDE_CONFIG_DIR` / `GROK_HOME`
    /// profile). Stored on `RootProject` in the app.
    @Published var profiles: [AgentEngine: String] = [.claude: "personal", .grok: "personal"]
    @Published var showsEngineChooser = false
    @Published var spawnDraft: AgentSpawnDraft?
    @Published var lastAction: String?

    let presets = ["orc-worker", "orc-pr-reviewer", "orc-db"]
    let worktrees = ["perf", "grok-agents", "onboarding"]

    var selected: MixedAgent? { agents.first { $0.id == selection } }

    var availableEngines: [AgentEngine] {
        AgentEngine.allCases.filter { availability[$0]?.isAvailable == true }
    }

    /// Team "+": ask only when there is a choice. One engine available →
    /// start it; none → say why.
    func plusTapped() {
        let engines = availableEngines
        switch engines.count {
        case 0: lastAction = "No agent available — install Claude Code or Grok Build and log in"
        case 1: quickSpawn(engines[0])
        default: showsEngineChooser = true
        }
    }

    func quickSpawn(_ engine: AgentEngine) {
        showsEngineChooser = false
        let n = agents.filter { $0.engine == engine }.count + 1
        let agent = MixedAgent(id: UUID().uuidString, name: "\(engine.rawValue)-\(n)", engine: engine,
                               model: engine.models[0], activity: .working)
        agents.append(agent)
        selection = agent.id
        lastAction = "New \(engine.label) agent"
    }

    func beginSpawn(_ engine: AgentEngine) {
        showsEngineChooser = false
        var draft = AgentSpawnDraft()
        draft.engine = engine
        draft.model = engine.models[0]
        spawnDraft = draft
    }

    func commit(_ draft: AgentSpawnDraft) {
        let name = draft.name.isEmpty ? "\(draft.engine.rawValue)-\(agents.count + 1)" : draft.name
        let agent = MixedAgent(id: UUID().uuidString, name: name, engine: draft.engine, model: draft.model,
                               effort: draft.effort, preset: draft.preset, worktree: draft.worktree,
                               activity: draft.prompt.isEmpty ? .none : .working)
        agents.append(agent)
        selection = agent.id
        spawnDraft = nil
        lastAction = "Spawned \(name) (\(draft.engine.shortLabel), \(draft.model))"
    }

    func switchEngine(_ agent: MixedAgent) {
        guard let i = agents.firstIndex(of: agent) else { return }
        let target: AgentEngine = agent.engine == .claude ? .grok : .claude
        agents[i].engine = target
        agents[i].model = target.models[0]
        lastAction = "Relaunched \(agent.name) on \(target.label) (fresh session, same cwd)"
    }
}
