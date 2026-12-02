import SwiftUI
import OrchestratorUI

/// Team section with Claude and Grok agents side by side, told apart by
/// their brand marks. The Team "+" asks which agent to start only when
/// more than one is available.
struct MixedTeamSidebar: View {
    @ObservedObject var model: MixedAgentsModel
    @State private var teamExpanded = true
    @State private var terminalsExpanded = true

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                    SidebarSection(title: "Team", icon: "person.2", isExpanded: $teamExpanded,
                                   count: model.agents.count, trailing: { plusButton }) {
                        ForEach(model.agents) { row($0) }
                    }
                    SidebarSection(title: "Terminals", icon: "terminal", isExpanded: $terminalsExpanded,
                                   trailing: { EmptyView() }) {
                        SidebarRow(id: "zsh", isSelected: false, label: "zsh", icon: .symbol("terminal"),
                                   statusDot: Color.secondary.opacity(0.4), onTap: {},
                                   trailing: { EmptyView() }, contextMenu: { EmptyView() })
                    }
                }
                .padding(.vertical, AppShellTokens.paddingS)
            }
            Divider()
            AvailabilitySimulator(model: model)
        }
    }

    private var plusButton: some View {
        Button { model.plusTapped() } label: {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(plusHelp)
        .solidPopover(isPresented: $model.showsEngineChooser, arrowEdge: .trailing) {
            EngineChooser(model: model)
        }
    }

    private var plusHelp: String {
        let engines = model.availableEngines
        switch engines.count {
        case 0: return "No agent available"
        case 1: return "New \(engines[0].label) agent"
        default: return "New agent…"
        }
    }

    private func row(_ agent: MixedAgent) -> some View {
        MixedTeamRow(agent: agent, isSelected: model.selection == agent.id) {
            model.selection = agent.id
        }
        .contextMenu {
            Button("Rename\u{2026}") {}
            Button("Branch") { model.lastAction = "Branch \(agent.name) (\(agent.engine.shortLabel) --fork-session)" }
            let other: AgentEngine = agent.engine == .claude ? .grok : .claude
            if model.availability[other]?.isAvailable == true {
                Button("Relaunch on \(other.shortLabel)") { model.switchEngine(agent) }
            }
            Divider()
            Button("Close", role: .destructive) { model.agents.removeAll { $0.id == agent.id } }
        }
    }
}

/// The "+" popover: one row per available engine (logo, name, the
/// project's account for it), Return starts the first. "New Agent…"
/// opens the full sheet.
struct EngineChooser: View {
    @ObservedObject var model: MixedAgentsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Start a new agent")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            ForEach(Array(model.availableEngines.enumerated()), id: \.element) { index, engine in
                ChooserRow(engine: engine, account: model.profiles[engine] ?? "default",
                           shortcut: "\(index + 1)") { model.quickSpawn(engine) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [])
            }
            Divider().padding(.vertical, 4)
            Button {
                model.beginSpawn(model.availableEngines.first ?? .claude)
            } label: {
                HStack {
                    Image(systemName: "slider.horizontal.3").frame(width: 18)
                    Text("New Agent\u{2026}")
                    Spacer()
                    Text("model, preset, worktree").foregroundStyle(.tertiary)
                }
                .font(.system(size: 12))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .frame(width: 300)
    }
}

private struct ChooserRow: View {
    let engine: AgentEngine
    let account: String
    let shortcut: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AgentEngineLogo(engine.mark, size: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(engine.label).font(.system(size: 13, weight: .semibold))
                    Text("\(account) profile · \(engine.models[0])")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(shortcut)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5)
                    .background(RoundedRectangle(cornerRadius: 3).stroke(Color.secondary.opacity(0.3)))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Color.accentColor.opacity(0.18) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Prototype-only: flip install/login per engine to see "+" ask, skip
/// the question (one engine), or explain (none).
private struct AvailabilitySimulator: View {
    @ObservedObject var model: MixedAgentsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("SIMULATE AVAILABILITY")
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.tertiary)
            ForEach(AgentEngine.allCases) { engine in
                HStack(spacing: 8) {
                    AgentEngineLogo(engine.mark, size: 12)
                    Text(engine.shortLabel).font(.system(size: 11)).frame(width: 44, alignment: .leading)
                    Toggle("installed", isOn: binding(engine, \.installed)).toggleStyle(.checkbox)
                    Toggle("logged in", isOn: binding(engine, \.loggedIn)).toggleStyle(.checkbox)
                }
                .font(.system(size: 10.5))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func binding(_ engine: AgentEngine, _ key: WritableKeyPath<EngineAvailability, Bool>) -> Binding<Bool> {
        Binding(get: { model.availability[engine]?[keyPath: key] ?? false },
                set: { model.availability[engine, default: .init()][keyPath: key] = $0 })
    }
}

/// One Team row: the app's `TeamRowView` anatomy, with the engine's mark
/// where the sparkle used to be.
struct MixedTeamRow: View {
    let agent: MixedAgent
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: AppShellTokens.paddingM) {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                EngineGlyph(engine: agent.engine, size: 13, selected: isSelected).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.name)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .white : .primary)
                        .lineLimit(1)
                    if let wt = agent.worktree {
                        Text(wt).font(.system(size: 10))
                            .foregroundStyle(isSelected ? Color.white.opacity(0.8) : .secondary)
                    }
                }
                Spacer(minLength: 4)
                if agent.queued > 0 {
                    // Grok has no push channel: messages wait for its next idle prompt.
                    HStack(spacing: 2) {
                        Image(systemName: "tray.and.arrow.down").font(.system(size: 9, weight: .semibold))
                        Text("\(agent.queued)").font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .help("\(agent.queued) message(s) queued — typed into Grok's prompt when it goes idle")
                }
                activityBadge
                if agent.unread > 0 { UnreadPill(count: agent.unread) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, AppShellTokens.paddingXS)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
                    .padding(.horizontal, 4)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var activityBadge: some View {
        switch agent.activity {
        case .working:
            ProgressView().controlSize(.mini).frame(width: 12, height: 12)
        case .finished:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 11))
                .foregroundStyle(isSelected ? .white : .green)
        case .needsInput(let reason):
            Image(systemName: "exclamationmark.bubble.fill").font(.system(size: 11))
                .foregroundStyle(isSelected ? .white : .orange)
                .help(reason)
        case .none:
            EmptyView()
        }
    }
}

/// Engine mark for rows and headers: brand colors normally, white on a
/// selected (accent-filled) row.
struct EngineGlyph: View {
    let engine: AgentEngine
    let size: CGFloat
    let selected: Bool

    var body: some View {
        AgentEngineLogo(engine.mark, size: size, monoColor: selected ? .white : nil)
    }
}
