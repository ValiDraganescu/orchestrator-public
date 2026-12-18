import Darwin
import Foundation
import OrchestratorShared

/// The local model servers the app started: one per model, effort, window
/// and slots (`llama-server` takes all three at start, not per request),
/// each on its own port, shared by every agent terminal that wants the same,
/// and stopped once no running terminal has used it for `grace`.
///
/// - `acquire` (from `Session.scheduleClaudeStartup`, so on every start,
///   resume and fork) returns where the terminal's requests go, starting
///   the server when it isn't up. It never waits: the launch command waits
///   for `/health` in the terminal. After the window or slots change in
///   Settings, the next terminal gets a new server: the old one keeps the
///   terminals already on it and stops once they are gone.
/// - `reconcile` (every 10 s) drops the terminals that no longer run (a
///   paused terminal doesn't count) and stops a server left without one.
/// - A server the user started by hand is never ours: with no effort
///   picked and something already listening at the model's `baseURL`, the
///   terminal uses that, and nothing here stops it.
/// - The table is saved (`<App Support>/local-model-servers.json`), so a
///   server that outlived the app (a crash) is found again at the next
///   launch and stopped after `grace` unless a terminal takes it.
///
/// Main thread only, like the store that calls it; the lock is for the
/// process termination handlers.
public final class LocalModelServers: @unchecked Sendable {
    public static let shared = LocalModelServers()
    public static let grace: TimeInterval = 60

    struct Server: Codable, Equatable {
        var model: String
        var effort: String
        var port: Int
        var pid: Int32
        /// What it was started with: the window each conversation gets and
        /// the slots (`-c <window × slots> -np <slots>`). Nil in a table
        /// saved before they were kept, until `attach` reads them back from
        /// the process's arguments.
        var contextWindow: Int?
        var slots: Int?
        var key: String { LocalModelServers.key(model: model, effort: effort, contextWindow: contextWindow, slots: slots) }
    }

    private let lock = NSLock()
    private var servers: [Server] = []
    /// Terminal → the server it uses.
    private var users: [UUID: String] = [:]
    private var idleSince: [String: Date] = [:]
    private var liveSessions: (() -> Set<UUID>)?
    private var timer: Timer?

    /// Terminals share a server only when they want the same model, effort,
    /// window and slots. A server started before the window changed must not
    /// take a new terminal: the terminal is told the new window
    /// (`CLAUDE_CODE_AUTO_COMPACT_WINDOW`) and the server refuses every
    /// request past its old one, so Claude Code compacts only after a refusal.
    static func key(model: String, effort: String, contextWindow: Int?, slots: Int?) -> String {
        "\(model)|\(effort)|\(contextWindow.map(String.init) ?? "?")x\(slots.map(String.init) ?? "?")"
    }

    private var tablePath: String {
        ((LocalModels.filePath as NSString).deletingLastPathComponent as NSString)
            .appendingPathComponent("local-model-servers.json")
    }

    /// Called once by the store: `liveSessions` names the running agent
    /// terminals. Takes back the servers of an earlier run of the app.
    public func attach(liveSessions: @escaping () -> Set<UUID>) {
        self.liveSessions = liveSessions
        if let data = FileManager.default.contents(atPath: tablePath),
           let saved = try? JSONDecoder().decode([Server].self, from: data) {
            let found = saved.compactMap(Self.recovered)
            lock.lock()
            servers = found
            for server in found { idleSince[server.key] = Date() }
            lock.unlock()
            if !found.isEmpty { Log.info("LocalModelServers: found \(found.count) server(s) from an earlier run") }
            save()
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.reconcile() }
    }

    /// Where `session`'s requests go; nil when `model` isn't a local model.
    public func acquire(model: String?, effort: String?, session: UUID) -> LocalModelEndpoint? {
        guard let local = LocalModels.named(model) else { return nil }
        guard local.isManaged, let command = local.startCommand,
              let base = URL(string: local.baseURL), let host = base.host else { return local.ownEndpoint }
        // Only a known level reaches the command line.
        let effort = effort.map { $0.lowercased() }.flatMap { LocalModels.efforts.contains($0) ? $0 : nil } ?? ""
        let basePort = base.port ?? 8088
        let key = Self.key(model: local.name, effort: effort, contextWindow: local.contextWindow, slots: local.slotCount)
        func endpoint(_ port: Int) -> LocalModelEndpoint {
            LocalModelEndpoint(baseURL: "\(base.scheme ?? "http")://\(host):\(port)", contextWindow: local.contextWindow, waits: true)
        }

        lock.lock()
        servers.removeAll { !Self.isAlive($0.pid) }
        let running = servers.first { $0.key == key }
        let taken = Set(servers.map(\.port))
        lock.unlock()
        if let running {
            use(key, by: session)
            return endpoint(running.port)
        }
        // No effort picked and a server of the user's own at the address.
        if effort.isEmpty, !taken.contains(basePort), Self.isListening(basePort) { return local.ownEndpoint }

        var port = basePort
        while taken.contains(port) || Self.isListening(port) { port += 1 }
        // The server divides `-c` between its slots: every conversation
        // gets the model's whole window. (Claude Code takes no compaction
        // window under 100k: a halved 131,072 was read as 100k, past the
        // slot's real 65,536.)
        var line = "exec \(command) -c \(local.contextWindow * local.slotCount) -np \(local.slotCount) --port \(port)"
        if !effort.isEmpty { line += " --reasoning-effort \(effort)" }
        let log = (LogPath.dir() as NSString).appendingPathComponent("local-model-\(port).log")
        FileManager.default.createFile(atPath: log, contents: Data("$ \(line)\n".utf8))
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-c", line]
        proc.standardInput = FileHandle.nullDevice
        let handle = FileHandle(forWritingAtPath: log)
        _ = try? handle?.seekToEnd()
        proc.standardOutput = handle ?? FileHandle.nullDevice
        proc.standardError = handle ?? FileHandle.nullDevice
        proc.terminationHandler = { [weak self] proc in
            try? handle?.close()
            Log.info("LocalModelServers: \(key) on port \(port) ended (status \(proc.terminationStatus)); log \(log)")
            self?.forget(pid: proc.processIdentifier)
        }
        do {
            try proc.run()
        } catch {
            Log.info("LocalModelServers: cannot start \(key): \(error.localizedDescription)")
            return endpoint(port)
        }
        Log.info("LocalModelServers: started \(key) on port \(port), pid \(proc.processIdentifier)")
        lock.lock()
        servers.append(Server(model: local.name, effort: effort, port: port, pid: proc.processIdentifier,
                              contextWindow: local.contextWindow, slots: local.slotCount))
        lock.unlock()
        use(key, by: session)
        save()
        return endpoint(port)
    }

    /// Drops the terminals that no longer run and stops every server no
    /// terminal has used for `grace`.
    public func reconcile(now: Date = Date()) {
        let live = liveSessions?() ?? []
        var stop: [Server] = []
        lock.lock()
        users = users.filter { live.contains($0.key) }
        let used = Set(users.values)
        for server in servers {
            if used.contains(server.key) {
                idleSince[server.key] = nil
            } else if let since = idleSince[server.key] {
                if now.timeIntervalSince(since) >= Self.grace { stop.append(server) }
            } else {
                idleSince[server.key] = now
            }
        }
        servers.removeAll { stop.contains($0) }
        for server in stop { idleSince[server.key] = nil }
        lock.unlock()
        guard !stop.isEmpty else { return }
        for server in stop {
            Log.info("LocalModelServers: no terminal uses \(server.key) (port \(server.port)); stopping pid \(server.pid)")
            kill(server.pid, SIGTERM)
        }
        save()
    }

    /// App quit: every server the app started goes with it.
    public func stopAll() {
        lock.lock()
        let all = servers
        servers = []
        users = [:]
        idleSince = [:]
        lock.unlock()
        for server in all { kill(server.pid, SIGTERM) }
        save()
    }

    /// One started server, for Settings ▸ Local Models.
    public struct Running: Hashable, Sendable {
        public let model: String
        public let effort: String
        public let port: Int
        /// The window each conversation gets and the slots it was started
        /// with; nil when the app couldn't read them back.
        public let contextWindow: Int?
        public let slots: Int?
        public let terminals: Int
    }

    public var running: [Running] {
        lock.lock()
        defer { lock.unlock() }
        return servers.map { server in
            Running(model: server.model, effort: server.effort, port: server.port,
                    contextWindow: server.contextWindow, slots: server.slots,
                    terminals: users.values.filter { $0 == server.key }.count)
        }
    }

    private func use(_ key: String, by session: UUID) {
        lock.lock()
        users[session] = key
        idleSince[key] = nil
        lock.unlock()
    }

    private func forget(pid: Int32) {
        lock.lock()
        servers.removeAll { $0.pid == pid }
        lock.unlock()
        save()
    }

    private func save() {
        lock.lock()
        let data = try? JSONEncoder().encode(servers)
        lock.unlock()
        guard let data else { return }
        try? data.write(to: URL(fileURLWithPath: tablePath), options: .atomic)
    }

    private static func isAlive(_ pid: Int32) -> Bool { pid > 0 && kill(pid, 0) == 0 }

    /// A saved entry that is still the server we started (the process lives
    /// and its arguments name the port: a pid can be reused by anything),
    /// with the window and slots it was started with read back from those
    /// arguments when the table didn't keep them. The start script's own
    /// flags come first (`start-server.sh` passes `-c 32768 --port 8088`)
    /// and the app's after them; the server takes the last of each.
    private static func recovered(_ server: Server) -> Server? {
        guard isAlive(server.pid), let args = HostChannels.arguments(of: server.pid),
              lastValue(of: "--port", in: args) == server.port else { return nil }
        var out = server
        if out.contextWindow == nil || out.slots == nil,
           let total = lastValue(of: "-c", in: args), let slots = lastValue(of: "-np", in: args), slots > 0 {
            out.contextWindow = total / slots
            out.slots = slots
        }
        return out
    }

    private static func lastValue(of flag: String, in args: [String]) -> Int? {
        guard let index = args.lastIndex(of: flag), index + 1 < args.count else { return nil }
        return Int(args[index + 1])
    }

    /// Whether something accepts connections on 127.0.0.1:`port` (a
    /// connect to the loopback answers at once either way).
    static func isListening(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(clamping: port)).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }
}
