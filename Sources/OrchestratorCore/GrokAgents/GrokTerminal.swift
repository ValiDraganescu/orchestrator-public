import Foundation
import OrchestratorShared

/// Launching Grok Build agents in a Team terminal — the Grok half of the
/// launch chokepoint (`ClaudeTerminal.launchCommand` is the Claude half).
///
/// Verified against grok 1.0.46–1.0.50 (`Sources/OrchestratorCore/GrokAgents/CLAUDE.md`):
/// - No `--mcp-config`: the orchestrator MCP server rides in a per-terminal
///   agent file's `mcpServers` (a YAML **list**), passed as `--agent <file>`.
///   Its body replaces only Grok Build's short agent section of the system
///   prompt, so it carries our channel guidance (+ a preset's body).
/// - `--trust` loads the project's `.claude/settings.local.json` hooks,
///   CLAUDE.md / AGENTS.md and `.claude/skills` with no startup dialog.
/// - `-s <uuid>` pins the session id for a new session; `--resume <id>`
///   reopens it; `--resume <src> --fork-session -s <new>` forks.
public enum GrokTerminal {
    /// `env GROK_HOME=… grok --trust --always-approve … --agent <file> …`.
    public static func launchCommand(
        grokPath: String,
        start: Start,
        agentFile: String,
        model: String? = nil,
        effort: String? = nil,
        rules: String? = nil,
        grokHome: String? = nil,
        docsFolder: String? = nil
    ) -> String {
        var parts = [grokPath, "--trust", "--always-approve"]
        switch start {
        case .new(let id):
            parts += ["-s", id]
        case .resume(let id):
            parts += ["--resume", id]
        case .fork(let source, let newID):
            parts += ["--resume", source, "--fork-session", "-s", newID]
        }
        parts += ["--agent", agentFile]
        if let model, !model.isEmpty { parts += ["--model", model] }
        if let effort, !effort.isEmpty { parts += ["--effort", effort] }
        // The project's one docs folder, only when its docs are ready
        // (`AgentDocsFolders`): the agent edits the docs there, outside its cwd.
        // It is named in the rules only. No `--add-dir`: grok 1.0.70 and 1.0.77
        // refuse to create the session with it ("additionalDirectories is not
        // supported: a session works only in its cwd"), which left the terminal
        // without a session; with `--always-approve` the agent reads and edits
        // the folder without it (both seen in a worktree, 2026-11-13).
        let docs = docsFolder.flatMap { $0.isEmpty ? nil : $0 }
        if let rules = AgentDocsPrompt.extended(rules, docsFolder: docs) { parts += ["--rules", rules] }
        let command = parts.map(shellQuote).joined(separator: " ")
        if let grokHome, !grokHome.isEmpty {
            return "env GROK_HOME=\(shellQuote(grokHome)) \(command)"
        }
        return command
    }

    public enum Start: Equatable {
        case new(String)
        case resume(String)
        case fork(source: String, newID: String)
    }

    /// How this spawn starts, from the persisted id, an optional one-shot
    /// fork source, and whether that id's session exists in `grokHome`.
    /// A persisted id whose session is gone (other profile, deleted) is
    /// reused for a fresh session — `-s` only needs it to be unused.
    public static func start(persistedID: String?, forkFrom: String?, grokHome: String?,
                             exists: (String, String?) -> Bool = { GrokHome.sessionDir(grokHome: $1, sessionID: $0) != nil },
                             mint: () -> String = { UUID().uuidString.lowercased() }) -> Start {
        if let forkFrom, !forkFrom.isEmpty { return .fork(source: forkFrom, newID: mint()) }
        if let id = persistedID, !id.isEmpty {
            return exists(id, grokHome) ? .resume(id) : .new(id)
        }
        return .new(mint())
    }

    // MARK: Agent file

    /// Where the per-terminal agent file lives: Orchestrator-owned, never
    /// in the user's repo.
    public static func agentFilePath(terminalID: UUID) -> String {
        let dir = (LogPath.dir() as NSString).deletingLastPathComponent
        return (dir as NSString).appendingPathComponent("grok-agents/\(terminalID.uuidString).md")
    }

    /// Writes the terminal's agent file (rewritten every spawn, so a moved
    /// `orc` or an edited preset is picked up). Returns its path.
    @discardableResult
    public static func writeAgentFile(terminalID: UUID, projectDir: String, preset: String?) throws -> String {
        let path = agentFilePath(terminalID: terminalID)
        var presetBody: String?
        var presetDescription: String?
        if let preset, !preset.isEmpty {
            let presetPath = (projectDir as NSString).appendingPathComponent(".claude/agents/\(preset).md")
            if let text = try? String(contentsOfFile: presetPath, encoding: .utf8) {
                if let parsed = try? SubagentFrontmatterParser.parse(text) {
                    presetBody = parsed.body
                    presetDescription = parsed.0.description
                } else {
                    presetBody = text
                }
            }
        }
        let content = agentFileContent(
            name: preset.flatMap { $0.isEmpty ? nil : $0 } ?? "orchestrator-agent",
            description: presetDescription ?? "Orchestrator team member (Grok Build)",
            orcPath: ProjectInitializer.resolveOrcBinary(),
            presetBody: presetBody)
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try content.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    /// Agent definition: `mcpServers` as a YAML list (a map fails to parse:
    /// "invalid type: map, expected a sequence"). Scalars are JSON-quoted,
    /// which is valid YAML for any path or text.
    public static func agentFileContent(name: String, description: String, orcPath: String, presetBody: String?) -> String {
        var body = channelGuidance
        if let presetBody {
            let trimmed = presetBody.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { body += "\n\n" + trimmed }
        }
        return """
        ---
        name: \(yamlQuote(name))
        description: \(yamlQuote(description))
        mcpServers:
          - name: orchestrator
            command: \(yamlQuote(orcPath))
            args: ["mcp"]
            env:
              ORCHESTRATOR_AGENT_ENGINE: "grok"
        ---
        \(body)

        """
    }

    /// What every Grok agent needs to know that Claude gets from the
    /// channel protocol: how messages reach it and how to answer.
    public static let channelGuidance = """
    You are a team member running in an Orchestrator terminal (Grok Build).

    Messages from other agents and from Orchestrator are typed into your prompt as blocks like:
    <channel source="orchestrator" from="name:1a2b3c4d" type="task" id="…">…</channel>
    Treat them like user input. Answer with the orchestrator MCP tools (search for them with search_tool): `send_message` with `to` = the `from` address, `type` = "result" for finished work (set `reply_to` to the message id), "status" for progress, "question" when blocked. A plain reply in the terminal is not seen by the sender.
    """

    /// Grok renders the inbound message the way Claude Code renders a
    /// channel notification.
    public static func channelBlock(from: String, type: String, id: String, replyTo: String?, content: String) -> String {
        var attrs = "source=\"orchestrator\" from=\"\(attr(from))\" type=\"\(attr(type))\" id=\"\(attr(id))\""
        if let replyTo, !replyTo.isEmpty { attrs += " reply_to=\"\(attr(replyTo))\"" }
        return "<channel \(attrs)>\n\(content)\n</channel>"
    }

    private static func attr(_ s: String) -> String {
        s.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\n", with: " ")
    }

    private static func yamlQuote(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes])) ?? Data()
        let array = String(decoding: data, as: UTF8.self)
        return String(array.dropFirst().dropLast())
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Grok Build's on-disk state: `~/.grok` or a profile's `GROK_HOME`.
public enum GrokHome {
    public static var master: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".grok")
    }

    public static func dir(grokHome: String?) -> String {
        guard let grokHome, !grokHome.isEmpty else { return master }
        return grokHome
    }

    /// `<home>/sessions/<percent-encoded cwd>/<id>/`. Found by scanning the
    /// cwd folders rather than re-deriving Grok's encoding.
    public static func sessionDir(grokHome: String?, sessionID: String) -> String? {
        let sessions = (dir(grokHome: grokHome) as NSString).appendingPathComponent("sessions")
        let fm = FileManager.default
        guard let cwdDirs = try? fm.contentsOfDirectory(atPath: sessions) else { return nil }
        for cwdDir in cwdDirs {
            let candidate = (sessions as NSString).appendingPathComponent("\(cwdDir)/\(sessionID)")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate, isDirectory: &isDir), isDir.boolValue { return candidate }
        }
        return nil
    }

    /// The manual `/rename` title in a session's `summary.json`
    /// (`generated_title` with `title_is_manual: true`), else nil.
    public static func manualTitle(summaryJSON data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let info = obj["info"] as? [String: Any] ?? [:]
        let manual = (obj["title_is_manual"] as? Bool) ?? (info["title_is_manual"] as? Bool) ?? false
        guard manual else { return nil }
        let title = (obj["generated_title"] as? String) ?? (info["generated_title"] as? String)
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}
