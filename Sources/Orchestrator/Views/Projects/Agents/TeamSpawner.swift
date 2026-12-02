import AppKit
import OrchestratorCore

/// What a new agent (the "+" menu, the New Agent sheet) spawns into: the
/// project, and the picked checkout.
struct NewAgentTarget: Identifiable {
    let id = UUID()
    let root: RootProject
    /// Linked worktree the agent starts in; nil = main checkout.
    var worktreePath: String?
    var worktreeBranch: String?
    /// Engines that can start here, in `AgentEngine.allCases` order.
    var available: [AgentAvailability]
    /// What the sheet's engine / model / effort start from (the "+" menu's
    /// picks); nil = the last configuration used.
    var launch: AgentLaunchConfig? = nil
}

/// One place that turns a spawn request into a session, so the "+" menu,
/// the New Agent sheet and the empty checkout screen agree. Every spawn
/// through it is recorded in the launch recents (`AgentLaunchRecentsStore`),
/// and a Claude one launches with the options last picked in the New agent
/// popover (`ClaudeLaunchOptionsStore`).
@MainActor
enum TeamSpawner {
    struct Options {
        var engine: AgentEngine
        var name: String? = nil
        var preset: String? = nil
        var model: String? = nil
        var effort: String? = nil
        var worktreePath: String? = nil
        var worktreeBranch: String? = nil
        /// A folder to start in outside any linked worktree (the treemap).
        var cwd: String? = nil
        var firstPrompt: String? = nil

        init(engine: AgentEngine, name: String? = nil, preset: String? = nil, model: String? = nil,
             effort: String? = nil, worktreePath: String? = nil, worktreeBranch: String? = nil,
             cwd: String? = nil, firstPrompt: String? = nil) {
            self.engine = engine
            self.name = name
            self.preset = preset
            self.model = model
            self.effort = effort
            self.worktreePath = worktreePath
            self.worktreeBranch = worktreeBranch
            self.cwd = cwd
            self.firstPrompt = firstPrompt
        }

        init(_ config: AgentLaunchConfig, worktreePath: String? = nil, worktreeBranch: String? = nil, cwd: String? = nil) {
            self.init(engine: config.engine, preset: config.agent, model: config.model, effort: config.effort,
                      worktreePath: worktreePath, worktreeBranch: worktreeBranch, cwd: cwd)
        }
    }

    @discardableResult
    static func spawn(_ options: Options, in root: RootProject, store: TerminalStore) -> TerminalSession {
        func clean(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }
        AgentLaunchRecentsStore.shared.record(AgentLaunchConfig(
            engine: options.engine, model: options.model, effort: options.effort, agent: options.preset))
        let launchOptions = options.engine == .claude ? ClaudeLaunchOptionsStore.shared.options : .standard
        if let path = options.worktreePath {
            return store.addClaudeChild(ofRoot: root, inWorktree: path, branch: options.worktreeBranch,
                                        customTitle: clean(options.name), agent: clean(options.preset),
                                        model: clean(options.model), effort: clean(options.effort),
                                        engine: options.engine, firstPrompt: clean(options.firstPrompt),
                                        launchOptions: launchOptions)
        }
        return store.addClaudeChild(ofRoot: root, initialCwd: options.cwd,
                                    customTitle: clean(options.name), agent: clean(options.preset),
                                    model: clean(options.model), effort: clean(options.effort),
                                    engine: options.engine, firstPrompt: clean(options.firstPrompt),
                                    launchOptions: launchOptions)
    }

    /// What a spawn in the picked checkout targets: the worktree (with its
    /// branch), else the main checkout.
    static func target(root: RootProject, scope: WorktreeScope, available: [AgentAvailability] = []) -> NewAgentTarget {
        let choices = WorktreeChoices.choices(for: root)
        let resolved = WorktreeChoices.resolved(scope, in: choices)
        if case .worktree(let path) = resolved {
            let branch = choices.first { $0.scope == resolved }?.branch
            return NewAgentTarget(root: root, worktreePath: path, worktreeBranch: branch, available: available)
        }
        return NewAgentTarget(root: root, available: available)
    }

    static func presentUnavailable(_ why: String) {
        let alert = NSAlert()
        alert.messageText = "No agent can start"
        alert.informativeText = why + "\n\nInstall Claude Code or Grok Build and log in (Settings → Claude Profiles / Grok Profiles)."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
