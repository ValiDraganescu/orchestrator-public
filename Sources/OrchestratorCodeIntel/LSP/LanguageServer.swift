import Foundation
import OrchestratorCore

/// One language server running for one worktree: found or installed,
/// started in the worktree, initialized, kept running (restarted after a
/// crash, at most 3 times in 3 minutes) and stopped when the worktree is
/// put away. Its state and its work-done progress (the server's own
/// indexing: "Indexing 40%") are what the worktree's status shows.
@MainActor
public final class LanguageServer: ObservableObject, Identifiable {
    public enum State: Equatable, Sendable {
        case idle
        case installing
        case starting
        case ready
        /// Not on this Mac; the text says how to get it.
        case unavailable(String)
        case failed(String)
        case stopped
    }

    /// A server's work-done progress (`$/progress`).
    public struct Work: Identifiable, Equatable, Sendable {
        public let id: String
        public var title: String
        public var message: String?
        public var percentage: Int?
    }

    public nonisolated let id: String
    public let name: String
    public let root: String
    let spec: ServerSpec
    @Published public private(set) var state: State = .idle
    @Published public private(set) var work: [Work] = []
    /// The server's name and version from `initialize` (`typescript-language-server 6.0.3`).
    @Published public private(set) var serverInfo: String?
    public let logPath: String

    /// Called once the server is initialized (again after a restart): the
    /// workspace re-opens its documents.
    var onReady: (() -> Void)?

    private(set) var triggerCharacters: Set<String> = []
    private(set) var resolveProvider = false
    /// The server takes incremental `didChange` ranges (else whole texts).
    private(set) var incrementalSync = true
    private var connection: RPCConnection?
    private var startTask: Task<Void, Never>?
    private var crashes: [Date] = []
    private var stopping = false
    private var installDir: String?

    init(spec: ServerSpec, root: String) {
        self.spec = spec
        self.root = root
        self.id = spec.id
        self.name = spec.name
        self.logPath = CodeIntelPaths.logs + "/\(spec.id)-\(CodeIntelPaths.key(for: root)).log"
    }

    var isReady: Bool { state == .ready }

    /// Starts it unless it is running, starting, or can't run.
    func start() {
        switch state {
        case .idle, .stopped, .failed: break
        default: return
        }
        stopping = false
        startTask = Task { [weak self] in await self?.launch() }
    }

    public func restart() {
        stop()
        crashes.removeAll()
        state = .idle
        start()
    }

    func stop() {
        stopping = true
        startTask?.cancel()
        if let connection {
            Task.detached {
                _ = try? await withTimeout(seconds: 2) { try await connection.request("shutdown") }
                connection.notify("exit")
                try? await Task.sleep(nanoseconds: 500_000_000)
                connection.terminate()
            }
        }
        connection = nil
        work = []
        state = .stopped
    }

    // MARK: Launch

    private func launch() async {
        state = .starting
        let toolchain = await Task.detached(priority: .userInitiated) { Toolchain.current() }.value
        let executable: String
        let arguments: [String]
        switch spec.launch {
        case .npm(let packages, let bin, let args):
            arguments = args
            if let found = ServerInstaller.installedBinary(packages: packages, bin: bin) {
                executable = found
                installDir = ServerInstaller.folder(for: packages)
            } else {
                guard CodeIntelSettings.autoInstall else {
                    state = .unavailable("Not installed: \(packages.joined(separator: ", "))")
                    return
                }
                guard toolchain.node != nil else {
                    state = .unavailable("Needs Node.js: none found on your login shell's PATH or under ~/.nvm")
                    return
                }
                state = .installing
                do {
                    let dir = try await ServerInstaller.shared.install(packages: packages, toolchain: toolchain)
                    installDir = dir
                    executable = dir + "/node_modules/.bin/" + bin
                } catch {
                    state = .failed("Install failed: \(error)")
                    return
                }
                state = .starting
            }
        case .system(let names, let xcrun, let args, let hint):
            arguments = args
            var found = names.lazy.compactMap { toolchain.which($0) }.first
            if found == nil, let xcrun {
                found = await Self.xcrunFind(xcrun, environment: toolchain.environment)
            }
            guard let found else {
                state = .unavailable("\(names.joined(separator: " / ")) not found. \(hint)")
                return
            }
            executable = found
        }
        guard !Task.isCancelled, !stopping else { return }

        let connection: RPCConnection
        do {
            connection = try RPCConnection(
                executable: executable, arguments: arguments, environment: toolchain.environment,
                cwd: root, log: logPath,
                onExit: { [weak self] status in
                    Task { @MainActor in self?.exited(status: status) }
                })
        } catch {
            state = .failed("Could not start \(executable): \(error.localizedDescription)")
            return
        }
        self.connection = connection
        connection.onNotification = { [weak self] method, params in
            Task { @MainActor in self?.handleNotification(method, params) }
        }
        let settings = spec.settings
        connection.onRequest = { [weak self] method, params, reply in
            switch method {
            case "workspace/configuration":
                let items = params?["items"]?.array ?? []
                reply(.success(.array(items.map { item in
                    item["section"]?.string.map { settings.lookup(section: $0) } ?? settings
                })))
            case "window/workDoneProgress/create":
                reply(.success(.null))
                if let token = Self.token(params?["token"]) {
                    Task { @MainActor in self?.beginWork(token) }
                }
            case "workspace/workspaceFolders":
                reply(.success(Self.folders(self?.root)))
            default:
                // client/registerCapability, window/showMessageRequest,
                // workspace/applyEdit…: accepted, nothing to do.
                reply(.success(.null))
            }
        }

        let params = initializeParams()
        do {
            let result = try await withTimeout(seconds: 90) {
                try await connection.request("initialize", params)
            }
            guard !stopping, self.connection === connection else { return }
            readCapabilities(result)
            connection.notify("initialized", [:])
            connection.notify("workspace/didChangeConfiguration", ["settings": spec.settings])
            state = .ready
            onReady?()
        } catch {
            guard !stopping else { return }
            state = .failed("Initialize failed: \(error)")
            connection.terminate()
            self.connection = nil
        }
    }

    private func exited(status: Int32) {
        guard !stopping else { return }
        connection = nil
        work = []
        crashes = crashes.filter { $0.timeIntervalSinceNow > -180 } + [Date()]
        if crashes.count > 3 {
            state = .failed("Stopped after crashing \(crashes.count) times (exit \(status)); see its log")
            return
        }
        state = .idle
        start()
    }

    private static func xcrunFind(_ tool: String, environment: [String: String]) async -> String? {
        let out = CodeIntelPaths.logs + "/xcrun-\(tool).out"
        let log = CodeIntelPaths.logs + "/xcrun.log"
        guard let outcome = try? await LoggedProcess.run("/usr/bin/xcrun", ["--find", tool], environment: environment,
                                                         log: log, stdout: out, timeout: 20),
              outcome.status == 0,
              let path = try? String(contentsOfFile: out, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return path
    }

    private nonisolated static func folders(_ root: String?) -> JSON {
        guard let root else { return .null }
        return [["uri": .string(LSP.uri(root)), "name": .string((root as NSString).lastPathComponent)]]
    }

    private func initializeParams() -> JSON {
        let completionKinds = JSON.array((1...25).map { .number(Double($0)) })
        let capabilities: JSON = [
            "general": ["positionEncodings": ["utf-16"]],
            "workspace": [
                "configuration": true,
                "workspaceFolders": true,
                "didChangeConfiguration": ["dynamicRegistration": false],
                "didChangeWatchedFiles": ["dynamicRegistration": true],
                "applyEdit": false,
            ],
            "window": ["workDoneProgress": true, "showMessage": [:]],
            "textDocument": [
                "synchronization": ["dynamicRegistration": false, "didSave": true, "willSave": false],
                "completion": [
                    "dynamicRegistration": false,
                    "contextSupport": true,
                    "completionItem": [
                        "snippetSupport": true,
                        "commitCharactersSupport": true,
                        "documentationFormat": ["markdown", "plaintext"],
                        "deprecatedSupport": true,
                        "preselectSupport": true,
                        "tagSupport": ["valueSet": [1]],
                        "insertReplaceSupport": true,
                        "labelDetailsSupport": true,
                        "insertTextModeSupport": ["valueSet": [1, 2]],
                        "resolveSupport": ["properties": ["documentation", "detail", "additionalTextEdits", "command"]],
                    ],
                    "completionItemKind": ["valueSet": completionKinds],
                    "completionList": ["itemDefaults": ["commitCharacters", "editRange", "insertTextFormat", "insertTextMode", "data"]],
                ],
                "hover": ["contentFormat": ["markdown", "plaintext"]],
                "signatureHelp": ["signatureInformation": ["documentationFormat": ["markdown", "plaintext"], "activeParameterSupport": true]],
                "publishDiagnostics": ["relatedInformation": false],
            ],
        ]
        var params: [String: JSON] = [
            "processId": .number(Double(ProcessInfo.processInfo.processIdentifier)),
            "clientInfo": ["name": "Orchestrator", "version": "1"],
            "rootPath": .string(root),
            "rootUri": .string(LSP.uri(root)),
            "workspaceFolders": Self.folders(root),
            "capabilities": capabilities,
            "trace": "off",
        ]
        if let options = spec.initializationOptions(root, installDir) { params["initializationOptions"] = options }
        return .object(params)
    }

    private func readCapabilities(_ result: JSON) {
        let caps = result["capabilities"]
        let completion = caps?["completionProvider"]
        triggerCharacters = Set((completion?["triggerCharacters"]?.array ?? []).compactMap(\.string))
        resolveProvider = completion?["resolveProvider"]?.bool ?? false
        let sync = caps?["textDocumentSync"]
        let change = sync?.int ?? sync?["change"]?.int ?? 2
        incrementalSync = change != 1
        if let info = result["serverInfo"], let name = info["name"]?.string {
            serverInfo = [name, info["version"]?.string].compactMap { $0 }.joined(separator: " ")
        }
    }

    // MARK: Notifications and progress

    private nonisolated static func token(_ json: JSON?) -> String? {
        if let s = json?.string { return s }
        if let n = json?.int { return String(n) }
        return nil
    }

    private func beginWork(_ token: String) {
        if !work.contains(where: { $0.id == token }) { work.append(Work(id: token, title: "Working")) }
    }

    private func handleNotification(_ method: String, _ params: JSON?) {
        switch method {
        case "$/progress":
            guard let token = Self.token(params?["token"]), let value = params?["value"] else { return }
            switch value["kind"]?.string {
            case "begin":
                work.removeAll { $0.id == token }
                work.append(Work(id: token, title: value["title"]?.string ?? "Working",
                                 message: value["message"]?.string, percentage: value["percentage"]?.int))
            case "report":
                if let index = work.firstIndex(where: { $0.id == token }) {
                    if let message = value["message"]?.string { work[index].message = message }
                    if let percentage = value["percentage"]?.int { work[index].percentage = percentage }
                }
            case "end":
                work.removeAll { $0.id == token }
            default:
                break
            }
        default:
            // Diagnostics, log and show messages, telemetry: not used yet.
            break
        }
    }

    // MARK: Messages

    func notify(_ method: String, _ params: JSON) {
        guard state == .ready, let connection else { return }
        connection.notify(method, params)
    }

    func request(_ method: String, _ params: JSON) async throws -> JSON {
        guard state == .ready, let connection else { throw RPCConnection.Closed() }
        return try await connection.request(method, params)
    }
}

/// App-wide code intelligence switches (`UserDefaults`).
public enum CodeIntelSettings {
    /// Install a missing npm language server the first time a file needs
    /// it (on by default).
    public static var autoInstall: Bool {
        get { UserDefaults.standard.object(forKey: "codeIntel.autoInstallServers") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "codeIntel.autoInstallServers") }
    }
}

struct TimedOut: Error, CustomStringConvertible {
    var description: String { "timed out" }
}

/// `operation`, or `TimedOut` after `seconds`.
func withTimeout<T: Sendable>(seconds: Double, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw TimedOut()
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}
