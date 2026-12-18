import AppKit
import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// Settings ▸ Local Models: the models Claude Code agents can run on
/// instead of Anthropic's (`LocalModels`), each pointed at the folder that
/// holds its server and `start-server.sh`, and the servers the app has
/// running now (`LocalModelServers`). Every change is saved to
/// `<App Support>/local-models.json` at once. The file is read in
/// `.task`, never in `body`.
struct LocalModelsSettings: View {
    @State private var models: [LocalModel] = []
    @State private var loaded = false
    /// What the file holds: only a real change is written.
    @State private var saved: [LocalModel] = []
    /// Per folder: whether it holds an executable start script.
    @State private var scripts: [String: Bool] = [:]
    @State private var servers: [LocalModelServers.Running] = []
    @State private var saveError: String?

    var body: some View {
        Form {
            Section {
                if models.isEmpty {
                    Text("No local models. Add a folder that holds a model's server and its start-server.sh.")
                        .scaledFont(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                ForEach(models.indices, id: \.self) { index in
                    row(index)
                }
                HStack {
                    Button("Add Folder\u{2026}") { addFolder() }
                    Spacer()
                    if let saveError {
                        Text(saveError).scaledFont(.system(size: 11)).foregroundStyle(.red)
                    }
                }
            } header: {
                Text("Models")
            } footer: {
                Text("A model shows in the Model menu of a new Claude Code agent. With a folder that holds start-server.sh, the app starts one server per effort and stops it when no agent uses it; after a change of window or slots, the next agent gets a new server. Without one, start the server yourself at the address. The orc-local-models skill tells an agent how to set a folder up.")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Section("Running servers") {
                if servers.isEmpty {
                    Text("None started by the app.")
                        .scaledFont(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                ForEach(servers, id: \.port) { server in
                    HStack {
                        Text(server.model).scaledFont(.system(size: 12, weight: .semibold))
                        Text(server.effort.isEmpty ? "default effort" : server.effort).scaledFont(.system(size: 12))
                        Spacer()
                        Text(serverLine(server))
                            .scaledFont(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task {
            let stored = await Task.detached { LocalModels.stored() ?? LocalModels.defaults }.value
            saved = stored
            models = stored
            loaded = true
            await probeScripts()
            while !Task.isCancelled {
                servers = LocalModelServers.shared.running
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        .onChange(of: models) { _, new in
            guard loaded, new != saved else { return }
            saved = new
            save(new)
        }
    }

    private func row(_ index: Int) -> some View {
        let model = models[index]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Name", text: $models[index].name)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)
                    .help("The name in the Model menu.")
                TextField("Address", text: $models[index].baseURL)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .help("Where a server you start yourself answers, and the first port the app tries for the servers it starts.")
                Button(role: .destructive) { models.remove(at: index) } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Remove this model from the list. Its folder is not touched.")
            }
            HStack {
                Text("Window").scaledFont(.system(size: 11)).foregroundStyle(.secondary)
                TextField("Tokens", value: $models[index].contextWindow, format: .number.grouping(.never))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    .help("The tokens one conversation gets. Claude Code takes nothing under 100,000.")
                Text("Slots").scaledFont(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.leading, 8)
                Text(String(model.slotCount)).scaledFont(.system(size: 12))
                Stepper("Slots", value: Binding(get: { model.slotCount }, set: { models[index].slots = $0 }), in: 1...8)
                    .labelsHidden()
                    .help("Conversations one started server holds at once. Each gets the whole window, and the server takes the memory for all of them when it starts.")
                Spacer()
            }
            HStack {
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                Text(model.folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "No folder")
                    .scaledFont(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Choose\u{2026}") { chooseFolder(for: index) }
                    .controlSize(.small)
            }
            Text(status(model))
                .scaledFont(.system(size: 11))
                .foregroundStyle(model.contextWindow < 100_000 ? .orange : .secondary)
        }
        .padding(.vertical, 2)
    }

    /// "port 8090 · 1,000,000 × 1 slot · 1 agent": the window and slots are
    /// the ones the server was started with, which can be older than the
    /// entry's.
    private func serverLine(_ server: LocalModelServers.Running) -> String {
        var parts = ["port \(String(server.port))"]
        if let window = server.contextWindow, let slots = server.slots {
            parts.append("\(window.formatted()) \u{00D7} \(slots) \(slots == 1 ? "slot" : "slots")")
        }
        parts.append("\(server.terminals) \(server.terminals == 1 ? "agent" : "agents")")
        return parts.joined(separator: " \u{00B7} ")
    }

    private func status(_ model: LocalModel) -> String {
        if model.contextWindow < 100_000 { return "Claude Code reads a window under 100,000 as 100,000: it would compact too late." }
        if model.startCommand?.isEmpty == false { return "The app starts its servers with the entry's own start command." }
        guard let folder = model.folder else { return "No folder: start the server yourself at the address. No effort choice." }
        switch scripts[folder] {
        case true?: return "start-server.sh found: the app starts and stops its servers."
        case false?: return "No executable start-server.sh in the folder: start the server yourself at the address."
        case nil: return ""
        }
    }

    private func pickFolder() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "The folder that holds the model's server and start-server.sh"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    /// A new entry from a folder: its `local-model.json` when it has one.
    private func addFolder() {
        guard let folder = pickFolder() else { return }
        Task {
            var model = await Task.detached { LocalModels.model(inFolder: folder) }.value
            let taken = Set(models.map(\.name))
            var n = 2
            let base = model.name
            while taken.contains(model.name) { model.name = "\(base)-\(n)"; n += 1 }
            models.append(model)
            await probeScripts()
        }
    }

    private func chooseFolder(for index: Int) {
        guard let folder = pickFolder(), models.indices.contains(index) else { return }
        models[index].folder = folder
        Task { await probeScripts() }
    }

    private func probeScripts() async {
        let folders = models.compactMap(\.folder)
        scripts = await Task.detached {
            var out: [String: Bool] = [:]
            for folder in folders { out[folder] = LocalModels.startScript(inFolder: folder) != nil }
            return out
        }.value
    }

    private func save(_ list: [LocalModel]) {
        Task.detached {
            do {
                try LocalModels.save(list)
                await MainActor.run { saveError = nil }
            } catch {
                await MainActor.run { saveError = "Not saved: \(error.localizedDescription)" }
            }
        }
    }
}
