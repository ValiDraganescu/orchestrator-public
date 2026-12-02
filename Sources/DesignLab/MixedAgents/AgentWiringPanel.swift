import SwiftUI
import OrchestratorUI

/// How Orchestrator launches and integrates the selected agent: the exact
/// command line, the per-launch agent file (Grok only), and a parity
/// checklist against what Claude terminals get today.
///
/// Grok facts behind this panel (grok 1.0.46, `~/.grok/docs/User-guide`):
/// no `--mcp-config`, so the orchestrator MCP server rides in a generated
/// agent file's `mcpServers` (`--agent <file>`); `--trust` loads the
/// project's `.claude/settings.json` hooks + CLAUDE.md + `.claude/skills`;
/// `-s <uuid>` pins the session id; `GROK_HOME` is the profile dir.
struct AgentWiringPanel: View {
    let agent: MixedAgent

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
                section("Launch command") { code(launchCommand) }
                if agent.engine == .grok {
                    section("Generated agent file") { code(agentFile) }
                }
                section("Parity with Claude terminals") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(parity, id: \.title) { ParityRow(item: $0) }
                    }
                }
            }
            .padding(AppShellTokens.paddingL)
        }
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    private func section<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.tertiary)
            content()
        }
    }

    private func code(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.25)))
    }

    private var launchCommand: String {
        let flags = [agent.model == "default" ? nil : "--model \(agent.model)",
                     agent.effort == "default" ? nil : "--effort \(agent.effort)"].compactMap { $0 }
        switch agent.engine {
        case .claude:
            return (["claude --dangerously-load-development-channels server:orchestrator",
                     "  --dangerously-skip-permissions --chrome",
                     "  --mcp-config '{\"mcpServers\":{\"orchestrator\":…}}'"]
                    + (agent.preset.map { ["  --agent \($0)"] } ?? [])
                    + flags.map { "  \($0)" }
                    + ["  --append-system-prompt '<prompt-extension.md>'"]).joined(separator: "\n")
        case .grok:
            return (["env GROK_HOME=~/.grok-profiles/personal \\",
                     "grok --trust --always-approve",
                     "  -s \(agent.sessionID.prefix(8))…",
                     "  --agent ~/Library/…/Orchestrator/grok-agents/\(agent.id.prefix(8)).md"]
                    + flags.map { "  \($0)" }
                    + ["  --rules '<prompt-extension.md>'"]).joined(separator: "\n")
        }
    }

    private var agentFile: String {
        """
        ---
        name: \(agent.preset ?? "orchestrator-agent")
        description: \(agent.preset.map { "translated from .claude/agents/\($0).md" } ?? "Orchestrator team member")
        mcpServers:
          orchestrator:
            command: /Applications/Orchestrator.app/Contents/MacOS/orc
            args: [mcp]
        ---
        \(agent.preset.map { "<body of .claude/agents/\($0).md>" } ?? "You are a Grok agent in an Orchestrator terminal…")
        """
    }

    private var parity: [ParityItem] {
        switch agent.engine {
        case .claude:
            return [ParityItem(.ok, "Everything", "Today's Claude terminal path, unchanged.")]
        case .grok:
            return [
                ParityItem(.ok, "Orchestrator MCP tools", "orc mcp in the generated agent file's mcpServers."),
                ParityItem(.partial, "Messages to this agent",
                           "No push channel in Grok. Queued, then typed into the prompt at its next idle (Stop hook)."),
                ParityItem(.ok, "Activity badges", "Claude-compatible hooks: UserPromptSubmit, Stop, Notification (permission_prompt). The orc hook parser must accept Grok's camelCase payload."),
                ParityItem(.ok, "Resume after restart", "-s <uuid> at spawn, --resume <uuid> after."),
                ParityItem(.ok, "Branch", "--resume <id> --fork-session."),
                ParityItem(.ok, "Rename mirroring", "Watch ~/.grok/sessions/<cwd>/<id>/summary.json title."),
                ParityItem(.ok, "Skills + project rules", "Reads .claude/skills, CLAUDE.md and AGENTS.md natively (trusted folder)."),
                ParityItem(.partial, "Subagent presets", "Translated from .claude/agents/*.md; tool names differ, so tools: whitelists need mapping."),
                ParityItem(.ok, "Profiles", "GROK_HOME per project, like CLAUDE_CONFIG_DIR."),
                ParityItem(.ok, "compact_terminal", "/compact exists in Grok."),
                ParityItem(.missing, "orc adopt", "Later: adopted sessions could pick an engine."),
            ]
        }
    }
}

struct ParityItem {
    enum Status { case ok, partial, missing }
    let status: Status
    let title: String
    let detail: String
    init(_ status: Status, _ title: String, _ detail: String) {
        self.status = status
        self.title = title
        self.detail = detail
    }
}

private struct ParityRow: View {
    let item: ParityItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(color).font(.system(size: 11))
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 11, weight: .semibold))
                Text(item.detail).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var symbol: String {
        switch item.status {
        case .ok: return "checkmark.circle.fill"
        case .partial: return "circle.lefthalf.filled"
        case .missing: return "circle.dashed"
        }
    }

    private var color: Color {
        switch item.status {
        case .ok: return .green
        case .partial: return .orange
        case .missing: return .secondary
        }
    }
}
