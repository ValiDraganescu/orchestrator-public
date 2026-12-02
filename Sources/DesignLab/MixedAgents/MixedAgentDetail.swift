import SwiftUI
import OrchestratorUI

/// Content pane: the selected agent's terminal, plus a "Wiring" column
/// that shows exactly how Orchestrator would launch and integrate it.
struct MixedAgentDetail: View {
    @ObservedObject var model: MixedAgentsModel
    @State private var showsWiring = true

    var body: some View {
        VStack(spacing: 0) {
            if let agent = model.selected {
                header(agent)
                Divider()
                HStack(spacing: 0) {
                    terminal(agent)
                    if showsWiring {
                        Divider()
                        AgentWiringPanel(agent: agent).frame(width: 380)
                    }
                }
            } else {
                EmptyState(icon: "person.2", title: "No agent selected", message: "Pick a Team row or press +.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppShellTokens.contentBackground, in: Rectangle())
        .overlay(alignment: .bottomTrailing) {
            if let action = model.lastAction {
                ActionToast(text: action).padding(AppShellTokens.paddingL)
            }
        }
        .onChange(of: model.lastAction) { _, value in
            guard value != nil else { return }
            ActionToast.scheduleDismiss(current: Binding(get: { model.lastAction }, set: { model.lastAction = $0 }))
        }
        .sheet(isPresented: Binding(get: { model.spawnDraft != nil }, set: { if !$0 { model.spawnDraft = nil } })) {
            AgentSpawnSheet(model: model)
        }
    }

    private func header(_ agent: MixedAgent) -> some View {
        HStack(spacing: AppShellTokens.paddingS) {
            EngineGlyph(engine: agent.engine, size: 12, selected: false)
            Text(agent.name).font(.system(size: 13, weight: .semibold))
            Chip(label: agent.engine.label, color: agent.engine.tint, style: .outlined, size: .compact)
            Chip(label: agent.model + (agent.effort == "default" ? "" : " · \(agent.effort)"),
                 color: .secondary, size: .compact)
            if let preset = agent.preset {
                Chip(label: preset, color: .purple, icon: "person.crop.square", size: .compact)
            }
            if let wt = agent.worktree {
                Chip(label: wt, color: .teal, icon: "arrow.triangle.branch", size: .compact)
            }
            Spacer()
            Toggle(isOn: $showsWiring) { Label("Wiring", systemImage: "point.3.connected.trianglepath.dotted") }
                .toggleStyle(.button)
                .controlSize(.small)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, 7)
    }

    private func terminal(_ agent: MixedAgent) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(transcript(agent).enumerated()), id: \.offset) { _, line in
                Text(line.0).font(.system(size: 12, design: .monospaced)).foregroundStyle(line.1)
            }
            Spacer()
        }
        .padding(AppShellTokens.paddingL)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(red: 0x28 / 255.0, green: 0x2c / 255.0, blue: 0x34 / 255.0), in: Rectangle())
    }

    private func transcript(_ agent: MixedAgent) -> [(String, Color)] {
        var out: [(String, Color)]
        switch agent.engine {
        case .claude:
            out = [("\u{2733} Claude Code · \(agent.model)", .secondary),
                   ("> pick up where we left off", .primary)]
        case .grok:
            out = [("grok build · \(agent.model) · always-approve", .secondary),
                   ("mcp: orchestrator connected (42 tools)", .secondary),
                   ("> [orchestrator · from orchestrator] Research how Grok Build handles hooks", .cyan),
                   ("\u{25CF} web_search  \"grok build hooks payload\"", .secondary),
                   ("\u{25CF} orchestrator__send_message  to=orchestrator", .secondary)]
        }
        switch agent.activity {
        case .needsInput(let r): out.append(("\u{26A0}\u{FE0E} \(r)", .orange))
        case .working: out.append(("\u{2026} working", .secondary))
        case .finished: out.append(("\u{2713} idle — waiting for your next prompt", .green))
        case .none: break
        }
        return out
    }
}

/// Bottom pane: the channel, showing how delivery differs per engine.
struct MixedAgentsChannelPane: View {
    @ObservedObject var model: MixedAgentsModel

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            Label("Channel", systemImage: "bubble.left.and.bubble.right").font(.system(size: 11, weight: .semibold))
            message("orchestrator → monetization", "pushed live (Claude channel)", .green)
            message("orchestrator → grok-research", "queued · typed into the prompt at next idle (Stop hook)", .orange)
            message("grok-research → orchestrator", "sent with the orchestrator MCP tool send_message", .green)
        }
        .padding(AppShellTokens.paddingL)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    private func message(_ route: String, _ how: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(route).font(.system(size: 11, weight: .medium))
            Text(how).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}
