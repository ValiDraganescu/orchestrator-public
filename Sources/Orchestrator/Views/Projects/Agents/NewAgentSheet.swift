import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// "New Agent…": pick the engine (only those that can start here), then
/// the knobs both engines share — name, preset (`.claude/agents/*.md`),
/// model, effort, checkout and an optional first prompt. Model and effort
/// start from the "+" menu's picks (`NewAgentTarget.launch`), else the last
/// configuration used on the engine; picking a preset takes the `model:` /
/// `effort:` its frontmatter sets, still overridable. Hoisted on
/// `ProjectsDetail`, driven by `AppState.newAgentTarget`.
struct NewAgentSheet: View {
    let target: NewAgentTarget
    let onDone: () -> Void
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var state: AppState

    @State private var engine: AgentEngine = .claude
    @State private var name = ""
    @State private var preset = ""
    @State private var model = ""
    @State private var effort = ""
    @State private var worktree = ""
    @State private var prompt = ""
    @State private var presets: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            Text("New Agent").scaledFont(.system(size: 15, weight: .semibold))
            HStack(spacing: AppShellTokens.paddingM) {
                ForEach(target.available, id: \.engine) { engineTile($0) }
            }
            Form {
                TextField("Name", text: $name, prompt: Text("automatic"))
                Picker("Preset", selection: $preset) {
                    Text("None").tag("")
                    ForEach(presets, id: \.self) { Text($0).tag($0) }
                }
                ModelEffortPickers(engine: engine, model: $model, effort: $effort)
                if !target.root.linkedWorktrees.isEmpty {
                    Picker("Checkout", selection: $worktree) {
                        Text("Main checkout").tag("")
                        ForEach(target.root.linkedWorktrees, id: \.path) { wt in
                            Text(wt.branch ?? (wt.path as NSString).lastPathComponent).tag(wt.path)
                        }
                    }
                }
                TextField("First prompt", text: $prompt, prompt: Text("optional"), axis: .vertical)
                    .lineLimit(3...6)
            }
            .formStyle(.grouped)
            .onChange(of: preset) { _, name in applyAgentFile(name) }
            if engine == .grok {
                Label("Channel messages to a Grok agent are typed into its prompt when it is idle.",
                      systemImage: "info.circle")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onDone).keyboardShortcut(.cancelAction)
                Button("Start", action: start).keyboardShortcut(.defaultAction)
            }
        }
        .padding(AppShellTokens.paddingXL)
        .frame(width: 480)
        .onAppear {
            let launch = target.launch.flatMap { l in target.available.contains { $0.engine == l.engine } ? l : nil }
            engine = launch?.engine ?? target.available.first?.engine ?? .claude
            load(launch ?? AgentLaunchRecentsStore.shared.quickStart(engine))
            worktree = target.worktreePath ?? ""
            presets = Self.presetNames(projectRoot: target.root.cwd)
        }
    }

    private func engineTile(_ entry: AgentAvailability) -> some View {
        let on = engine == entry.engine
        return Button {
            guard engine != entry.engine else { return }
            engine = entry.engine
            load(AgentLaunchRecentsStore.shared.quickStart(entry.engine))
        } label: {
            HStack(spacing: 8) {
                AgentEngineLogo(entry.engine.mark, size: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.engine.label).scaledFont(.system(size: 12, weight: .semibold))
                    Text(entry.account ?? "\(entry.profileName ?? "default") profile")
                        .scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.secondaryInk).lineLimit(1)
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

    private func start() {
        let branch = target.root.linkedWorktrees.first { $0.path == worktree }?.branch
        let session = TeamSpawner.spawn(.init(
            engine: engine, name: name, preset: preset, model: model, effort: effort,
            worktreePath: worktree.isEmpty ? nil : worktree,
            worktreeBranch: worktree.isEmpty ? nil : (branch ?? target.worktreeBranch),
            firstPrompt: prompt), in: target.root, store: store)
        state.selectTerminalSession(session.id)
        onDone()
    }

    private func load(_ config: AgentLaunchConfig) {
        model = config.model ?? ""
        effort = config.effort ?? ""
    }

    /// The picked agent file's own model / effort, when it sets them.
    private func applyAgentFile(_ name: String) {
        guard !name.isEmpty else { return }
        let path = (target.root.cwd as NSString).appendingPathComponent(".claude/agents/\(name).md")
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        let values = AgentLaunchCatalog.agentFileValues(content)
        if let m = values.model { model = m }
        if let e = values.effort { effort = e }
    }

    /// `<root>/.claude/agents/*.md` names, read once when the sheet opens.
    static func presetNames(projectRoot: String) -> [String] {
        let dir = (projectRoot as NSString).appendingPathComponent(".claude/agents")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return files.filter { $0.hasSuffix(".md") }.map { String($0.dropLast(3)) }.sorted()
    }
}
