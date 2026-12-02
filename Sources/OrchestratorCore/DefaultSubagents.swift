import Foundation

/// Bundled default subagent definitions written into `<projectRoot>/.claude/agents/`
/// by `ProjectInitializer` on first init. Each file is a **valid Claude Code
/// subagent** — proper YAML frontmatter (`name`, `description`, `tools`,
/// `model: inherit`) followed by the system-prompt body.
///
/// Dual-use bodies: when invoked via Claude Code's `/agents` the body is the
/// subagent's system prompt. When a caller uses `send_agent_message`, the
/// frontmatter is stripped and the `{{UPPER_SNAKE}}` placeholders in the
/// "Task brief" section are substituted before delivery as a channel task
/// message. `{{MANAGER_ADDRESS}}` and `{{ROLE}}` are auto-injected; any other
/// placeholders (e.g. `{{TASK_DESCRIPTION}}`) must be supplied by the caller
/// or the send is rejected.
///
/// Bodies live as standalone `.md` files under
/// `Sources/OrchestratorCore/Resources/default-subagents/`.
public enum DefaultSubagents {
    /// Stable ordering — the sidebar and re-init flow iterate in this order.
    /// Adding a new subagent means adding (a) its filename here and (b) a
    /// matching `Resources/default-subagents/<name>.md` file.
    private static let names: [String] = [
        "orc-pr-reviewer",
        "orc-db",
    ]

    /// Defaults we used to ship (the removed Factory's stage agents).
    /// `ProjectInitializer` deletes them from `.claude/agents/`.
    static let retired: [String] = [
        "orc-factory-worker",
        "orc-factory-reviewer",
        "orc-factory-planner",
        "orc-factory-architect",
    ]

    public static let all: [(name: String, content: String)] = names.map {
        (name: $0, content: loadResource($0))
    }

    private static func loadResource(_ name: String) -> String {
        guard let url = Bundle.coreResources.url(
            forResource: name,
            withExtension: "md",
            subdirectory: "default-subagents"
        ) else {
            fatalError("DefaultSubagents: missing bundled resource default-subagents/\(name).md — check Package.swift `.copy` entries and that the file is in Sources/OrchestratorCore/Resources/default-subagents/")
        }
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            fatalError("DefaultSubagents: failed to read \(url.path): \(error)")
        }
    }
}
