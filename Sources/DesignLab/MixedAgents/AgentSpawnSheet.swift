import SwiftUI
import OrchestratorUI

/// "New Agent…": engine first, then the knobs both engines share. The
/// model and effort lists follow the engine.
struct AgentSpawnSheet: View {
    @ObservedObject var model: MixedAgentsModel
    @State private var draft = AgentSpawnDraft()

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            Text("New Agent").font(.system(size: 15, weight: .semibold))
            HStack(spacing: AppShellTokens.paddingM) {
                // Only engines that can start here (installed + logged in).
                ForEach(model.availableEngines) { engine in engineTile(engine) }
            }
            Form {
                TextField("Name", text: $draft.name, prompt: Text("auto"))
                Picker("Preset", selection: $draft.preset) {
                    Text("None").tag(String?.none)
                    ForEach(model.presets, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                Picker("Model", selection: $draft.model) {
                    ForEach(draft.engine.models, id: \.self) { Text($0).tag($0) }
                }
                Picker("Effort", selection: $draft.effort) {
                    ForEach(draft.engine.efforts, id: \.self) { Text($0).tag($0) }
                }
                Picker("Checkout", selection: $draft.worktree) {
                    Text("main checkout").tag(String?.none)
                    ForEach(model.worktrees, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                TextField("First prompt", text: $draft.prompt, prompt: Text("optional"), axis: .vertical)
                    .lineLimit(3...6)
            }
            .formStyle(.grouped)
            if draft.engine == .grok {
                Label("Messages to Grok agents are queued and typed in when the agent goes idle.",
                      systemImage: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.spawnDraft = nil }.keyboardShortcut(.cancelAction)
                Button("Start") { model.commit(draft) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(AppShellTokens.paddingXL)
        .frame(width: 460)
        .onAppear { if let d = model.spawnDraft { draft = d } }
    }

    private func engineTile(_ engine: AgentEngine) -> some View {
        let on = draft.engine == engine
        return Button {
            draft.engine = engine
            draft.model = engine.models[0]
            draft.effort = "default"
        } label: {
            HStack(spacing: 8) {
                EngineGlyph(engine: engine, size: 16, selected: false)
                VStack(alignment: .leading, spacing: 1) {
                    Text(engine.label).font(.system(size: 12, weight: .semibold))
                    Text("\(model.profiles[engine] ?? "default") profile")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? Color.accentColor : Color.secondary.opacity(0.2)))
        }
        .buttonStyle(.plain)
    }
}
