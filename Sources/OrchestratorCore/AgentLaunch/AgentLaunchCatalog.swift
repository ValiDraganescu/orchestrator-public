import Foundation

/// What a new agent starts with: the engine, its model and effort, and the
/// agent file (`.claude/agents/<name>.md`) when started from one. A nil
/// model / effort passes no flag (the CLI's default, or the agent file's
/// frontmatter, applies).
public struct AgentLaunchConfig: Codable, Hashable, Sendable {
    public var engine: AgentEngine
    public var model: String?
    public var effort: String?
    public var agent: String?

    public init(engine: AgentEngine, model: String? = nil, effort: String? = nil, agent: String? = nil) {
        self.engine = engine
        self.model = Self.clean(model)
        self.effort = Self.clean(effort)?.lowercased()
        self.agent = Self.clean(agent)
    }

    /// Trimmed, blanks as nil, effort lowercased: two configs that launch
    /// the same agent compare equal (the recents dedupe on this).
    public var normalized: AgentLaunchConfig {
        AgentLaunchConfig(engine: engine, model: model, effort: effort, agent: agent)
    }

    /// One line for a row: `opus · medium`, `grok-4.7 · high · reviewer`.
    public var summary: String {
        var parts = [model ?? "default model", effort ?? "default effort"]
        if let agent { parts.append(agent) }
        return parts.joined(separator: " \u{00B7} ")
    }

    private static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

/// The one list of models and effort levels each engine takes, and what a
/// new agent starts with. Every picker (the "+" menu, New Agent, the
/// worktree sheet, the PR reviewer box) reads it.
///
/// Verified against the installed CLIs (2026-11-09):
/// - Claude Code 2.1.321 `claude --help`: `--model` takes an alias (`opus`,
///   `sonnet`, `fable`; `haiku` is an alias too) or a full model name;
///   `--effort` takes `low, medium, high, xhigh, max`.
/// - Grok Build 1.0.70: `grok models` lists `grok-4.7` (default),
///   `grok-4.7-build-fast`, `grok-4.6`, `grok-4.5`; `--effort` (alias of
///   `--reasoning-effort`) is per model in `~/.grok/models_cache.json`:
///   `low, medium, high, xhigh` with `high` the default, `grok-4.5` without
///   `xhigh`.
public enum AgentLaunchCatalog {
    /// Whether the engine's CLI takes `--model` / `--effort` (the pickers
    /// hide for an engine that doesn't).
    public static func supportsModel(_ engine: AgentEngine) -> Bool {
        switch engine {
        case .claude, .grok: return true
        }
    }

    public static func supportsEffort(_ engine: AgentEngine) -> Bool {
        switch engine {
        case .claude, .grok: return true
        }
    }

    public static func models(_ engine: AgentEngine) -> [String] {
        switch engine {
        case .claude: return ["opus", "sonnet", "haiku", "fable"] + LocalModels.all().map(\.name)
        case .grok: return ["grok-4.7", "grok-4.7-build-fast", "grok-4.6", "grok-4.5"]
        }
    }

    /// The effort levels `model` takes on `engine` (all of the engine's
    /// when the model is nil or unknown).
    public static func efforts(_ engine: AgentEngine, model: String? = nil) -> [String] {
        switch engine {
        case .claude:
            // A local model's thinking is set when its server starts: the
            // server's levels when the app starts it, else no effort.
            if let local = LocalModels.named(model) { return local.isManaged ? LocalModels.efforts : [] }
            return ["low", "medium", "high", "xhigh", "max"]
        case .grok:
            if model == "grok-4.5" { return ["low", "medium", "high"] }
            return ["low", "medium", "high", "xhigh"]
        }
    }

    /// What a new agent on `engine` starts with when nothing was used yet:
    /// Claude Code opus / medium; Grok Build its own defaults, spelled out.
    public static func defaults(_ engine: AgentEngine) -> AgentLaunchConfig {
        switch engine {
        case .claude: return AgentLaunchConfig(engine: .claude, model: "opus", effort: "medium")
        case .grok: return AgentLaunchConfig(engine: .grok, model: "grok-4.7", effort: "high")
        }
    }

    /// `choices` with `current` added at the end when it isn't one of them
    /// (an agent file's full model id), so a picker never loses its value.
    public static func choices(_ choices: [String], keeping current: String?) -> [String] {
        guard let current, !current.isEmpty, !choices.contains(current) else { return choices }
        return choices + [current]
    }

    /// The `model:` / `effort:` an agent file's frontmatter sets (nil when
    /// absent or `inherit`). Lenient: a file the strict subagent parser
    /// refuses still yields what it says.
    public static func agentFileValues(_ content: String) -> (model: String?, effort: String?) {
        var lines = content.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }[...]
        while lines.first?.isEmpty == true { lines = lines.dropFirst() }
        guard lines.first == "---" else { return (nil, nil) }
        var model: String?
        var effort: String?
        for line in lines.dropFirst() {
            if line == "---" { break }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let q = value.first, q == "\"" || q == "'", value.last == q {
                value = String(value.dropFirst().dropLast())
            }
            guard !value.isEmpty, value.lowercased() != "inherit" else { continue }
            if key == "model" { model = value }
            if key == "effort" { effort = value.lowercased() }
        }
        return (model, effort)
    }

    /// `config` with an effort the model takes: one it doesn't (switching
    /// to `grok-4.5` from `xhigh`) becomes the engine's default effort.
    public static func fitted(_ config: AgentLaunchConfig) -> AgentLaunchConfig {
        var out = config.normalized
        if efforts(out.engine, model: out.model).isEmpty { out.effort = nil }
        if let effort = out.effort, !efforts(out.engine, model: out.model).contains(effort),
           efforts(out.engine).contains(effort) || LocalModels.efforts.contains(effort) {
            out.effort = defaults(out.engine).effort
        }
        return out
    }
}
