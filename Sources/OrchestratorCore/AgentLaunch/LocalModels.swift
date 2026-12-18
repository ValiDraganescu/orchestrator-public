import Foundation
import OrchestratorShared

/// A model served on this machine through an Anthropic-style API (for
/// example llama.cpp's `llama-server`), which Claude Code can run on
/// instead of Anthropic's models.
public struct LocalModel: Codable, Hashable, Sendable {
    /// What the model picker shows and `TerminalSession.model` holds.
    public var name: String
    /// The server, e.g. `http://127.0.0.1:8088` (`ANTHROPIC_BASE_URL`).
    public var baseURL: String
    /// The window one conversation gets: Claude Code compacts before it
    /// (`CLAUDE_CODE_AUTO_COMPACT_WINDOW`, which takes nothing under
    /// 100,000). A server of the user's own is started with it as `-c`
    /// and one slot; a server the app starts gets it times `slots`.
    public var contextWindow: Int
    /// The command that starts the server (`llama-server …` or a script
    /// that passes its arguments on to it). With it the app starts and
    /// stops servers itself, one per effort (`LocalModelServers`), adding
    /// `-c`, `-np`, `--port` and `--reasoning-effort`. Without it the
    /// server at `baseURL` is the user's to start, and there is no effort.
    public var startCommand: String?
    /// The model's folder: where its server, model files and
    /// `start-server.sh` live (Settings ▸ Local Models). When no
    /// `startCommand` is given, `<folder>/start-server.sh` is the start
    /// command (`LocalModels.resolved`).
    public var folder: String?
    /// Parallel conversations per started server (`-np`, 2 when unset),
    /// each with the whole `contextWindow`.
    public var slots: Int?

    public init(name: String, baseURL: String, contextWindow: Int, startCommand: String? = nil, folder: String? = nil, slots: Int? = nil) {
        self.folder = folder
        self.name = name
        self.baseURL = baseURL
        self.contextWindow = contextWindow
        self.startCommand = startCommand
        self.slots = slots
    }

    /// Whether the app starts this model's servers.
    public var isManaged: Bool { startCommand?.isEmpty == false }

    public var slotCount: Int { max(1, slots ?? 2) }

    /// The server at `baseURL` as it is: the user's own.
    public var ownEndpoint: LocalModelEndpoint {
        LocalModelEndpoint(baseURL: baseURL, contextWindow: contextWindow, waits: false)
    }

    /// The inline `env` values that point Claude Code at the server:
    /// every model name it may ask for goes to this one model, no calls to
    /// Anthropic, and the real window instead of the 1,000,000 tokens it
    /// assumes for a model it doesn't know.
    public func environment(_ endpoint: LocalModelEndpoint) -> [(name: String, value: String)] {
        [
            ("ANTHROPIC_BASE_URL", endpoint.baseURL),
            ("ANTHROPIC_AUTH_TOKEN", "local"),
            ("ANTHROPIC_MODEL", name),
            ("ANTHROPIC_DEFAULT_OPUS_MODEL", name),
            ("ANTHROPIC_DEFAULT_SONNET_MODEL", name),
            ("ANTHROPIC_DEFAULT_HAIKU_MODEL", name),
            ("CLAUDE_CODE_SUBAGENT_MODEL", name),
            ("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "1"),
            // Every MCP tool is loaded up front: a tool search answers with
            // a `tool_reference` block, which the model's chat template
            // refuses (llama-server answers 500, "Unexpected content part
            // type tool_reference").
            ("ENABLE_TOOL_SEARCH", "false"),
            ("CLAUDE_CODE_AUTO_COMPACT_WINDOW", String(endpoint.contextWindow)),
        ]
    }

    /// Whether the server answers `/health` within 2 s.
    public func isUp() async -> Bool {
        guard let url = URL(string: baseURL)?.appendingPathComponent("health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }
}

/// Where one local agent's requests go: the server and the window it gets
/// there. `waits`: the app has just started (or may still be loading) that
/// server, so the launch waits for its `/health` before `claude`.
public struct LocalModelEndpoint: Hashable, Sendable {
    public var baseURL: String
    public var contextWindow: Int
    public var waits: Bool

    public init(baseURL: String, contextWindow: Int, waits: Bool) {
        self.baseURL = baseURL
        self.contextWindow = contextWindow
        self.waits = waits
    }
}

/// The local models a Claude Code agent can start on: the entries of
/// `<App Support>/local-models.json` (`[{"name", "baseURL",
/// "contextWindow", "folder"?, "slots"?, "startCommand"?}]`, edited in
/// Settings ▸ Local Models), or `defaults` while that file doesn't exist. An
/// agent terminal whose model is one of these names runs on that server
/// (`ClaudeTerminal.launchCommand`), on every resume too, because the
/// model is persisted with the terminal.
///
/// Read once and cached (`all()` is called from view bodies); `reload()`
/// reads the file again, off main, when the New agent pane opens.
public enum LocalModels {
    public static let defaults = [
        LocalModel(name: "qwen4-local", baseURL: "http://127.0.0.1:8088", contextWindow: 131_072),
    ]

    /// The thinking efforts `llama-server --reasoning-effort` takes; the
    /// effort picker of a model the app starts.
    public static let efforts = ["minimal", "low", "medium", "high", "xhigh", "max"]

    /// Appended to a local agent's system prompt. Claude Code has no
    /// channels on a local model, so messages are typed into its prompt
    /// (`TypedInbox`) and it has to answer with the tool.
    public static let channelGuidance = """
    # Messages from other agents

    You are a team member running in an Orchestrator terminal. Messages from other agents and from Orchestrator are typed into your prompt as blocks like:
    <channel source="orchestrator" from="name:1a2b3c4d" type="task" id="…">…</channel>
    Treat them like user input. Answer with the orchestrator MCP tool `send_message` (`mcp__orchestrator__send_message`): `to` = the block's `from` address, `type` = "result" for finished work (set `reply_to` to the block's `id`), "status" for progress, "question" when blocked. A plain reply in the terminal is not seen by the sender.
    """

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: [LocalModel]?

    public static var filePath: String {
        let fm = FileManager.default
        let base = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? fm.homeDirectoryForCurrentUser
        return base.appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("local-models.json").path
    }

    public static func all() -> [LocalModel] {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let loaded = load()
        cached = loaded
        return loaded
    }

    public static func reload() {
        let loaded = load()
        lock.lock()
        cached = loaded
        lock.unlock()
    }

    /// The local model `model` names, if any.
    public static func named(_ model: String?) -> LocalModel? {
        guard let model, !model.isEmpty else { return nil }
        return all().first { $0.name == model }
    }

    /// The script a model folder holds: it starts the server and passes
    /// its arguments on to it, last (the app adds `-c`, `-np`, `--port`,
    /// `--reasoning-effort`).
    public static let startScriptName = "start-server.sh"
    /// Optional, in a model folder: `{"name", "port", "contextWindow",
    /// "slots"}`, what Settings fills in when the folder is picked.
    public static let manifestName = "local-model.json"

    public struct Manifest: Codable, Sendable {
        public var name: String?
        public var port: Int?
        public var contextWindow: Int?
        public var slots: Int?
    }

    /// The model a folder describes: its manifest's values, else the
    /// folder's name, the default address and window.
    public static func model(inFolder folder: String) -> LocalModel {
        let path = (folder as NSString).appendingPathComponent(manifestName)
        let manifest = FileManager.default.contents(atPath: path).flatMap { try? JSONDecoder().decode(Manifest.self, from: $0) }
        let fallback = (folder as NSString).lastPathComponent
        return LocalModel(name: manifest?.name ?? fallback,
                          baseURL: "http://127.0.0.1:\(manifest?.port ?? 8088)",
                          contextWindow: manifest?.contextWindow ?? 131_072,
                          folder: folder, slots: manifest?.slots)
    }

    public static func startScript(inFolder folder: String) -> String? {
        let path = ((folder as NSString).expandingTildeInPath as NSString).appendingPathComponent(startScriptName)
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    /// The entries of the file as they are (no start command filled in),
    /// for Settings; nil when there is no file.
    public static func stored() -> [LocalModel]? {
        guard let data = FileManager.default.contents(atPath: filePath) else { return nil }
        return try? JSONDecoder().decode([LocalModel].self, from: data)
    }

    /// Writes the list and makes it the one in use.
    public static func save(_ models: [LocalModel]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(atPath: (filePath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try encoder.encode(models).write(to: URL(fileURLWithPath: filePath), options: .atomic)
        reload()
    }

    /// An entry as launches use it: a folder with a start script gives the
    /// start command when none is set.
    static func resolved(_ model: LocalModel) -> LocalModel {
        var out = model
        if out.startCommand?.isEmpty != false, let folder = out.folder, let script = startScript(inFolder: folder) {
            out.startCommand = "'" + script.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        return out
    }

    /// An unreadable file gives the defaults; entries without a name or a
    /// server are dropped.
    private static func load() -> [LocalModel] {
        guard let data = FileManager.default.contents(atPath: filePath) else { return defaults }
        guard let list = try? JSONDecoder().decode([LocalModel].self, from: data) else {
            Log.info("LocalModels: \(filePath) is not a list of {name, baseURL, contextWindow}; using the defaults")
            return defaults
        }
        return list.filter { !$0.name.isEmpty && URL(string: $0.baseURL)?.host != nil }.map(resolved)
    }
}
