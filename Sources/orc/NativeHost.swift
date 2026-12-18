import Darwin
import Foundation
import OrchestratorShared

/// Browser native-messaging host loop.
///
/// `orc` doubles as a Chrome / Firefox native-messaging host: when the OS
/// looks up `com.orchestrator.assistant` and execs the binary, it passes a
/// browser-extension origin (`chrome-extension://<id>/`) or extension id
/// (`name@domain.tld`) as argv[1], pipes framed JSON messages over stdin,
/// and expects framed JSON responses on stdout.
///
/// We do not attempt to do anything ourselves — every event becomes a
/// `Request` on the running GUI app's project control socket and the
/// response is forwarded back. Touch ID, vault state, and all crypto live
/// GUI-side; this process is a thin transport.
///
/// Wire format (Chrome Native Messaging spec):
///   [4-byte little-endian uint32 length][JSON payload bytes]
///   max 1 MiB per message.
///
/// Diagnostics: `~/Library/Application Support/Orchestrator/logs/orc-native-host.log`.
enum NativeHost {

    /// argv[0] is always the binary path. argv[1] is the trigger value
    /// passed by the browser. Returns `true` when this looks like a
    /// native-messaging invocation, so `main.swift` can short-circuit
    /// before its own argv parser claims the value.
    static func looksLikeNativeMessagingArg(_ arg: String) -> Bool {
        if arg.hasPrefix("chrome-extension://") { return true }
        // Firefox extension id form: `name@domain.tld`. Be conservative —
        // reject anything that contains whitespace (no shell command would
        // ever look like this) and require exactly one `@`.
        if arg.contains(" ") { return false }
        let atParts = arg.split(separator: "@", omittingEmptySubsequences: false)
        if atParts.count == 2,
           !atParts[0].isEmpty,
           atParts[1].contains("."),
           !atParts[1].hasSuffix(".") {
            return true
        }
        return false
    }

    static func run(triggerArg: String, testEcho: Bool = false) {
        let pid = ProcessInfo.processInfo.processIdentifier
        log("=== orc native-host start pid=\(pid) trigger=\(truncate(triggerArg, 80)) testEcho=\(testEcho)")

        // Reused for the life of this invocation. Browsers commonly batch
        // search → fill into a single host process, so caching avoids
        // re-walking the sockets dir for the second call. We re-verify
        // the socket on every event (a stale path falls back to rescan).
        var cachedSocket: String?

        while true {
            guard let messageData = readMessage() else {
                log("readMessage returned nil — clean EOF or read error; exiting")
                return
            }

            let started = Date()
            let event = parseEvent(messageData) ?? "<unparsed>"

            if testEcho {
                // Used by the unit test harness — bypass the control-socket
                // dependency so we can test the wire-format reader/writer
                // without the GUI running.
                writeResult(["echo": String(data: messageData, encoding: .utf8) ?? ""])
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                log("event=\(event) test-echo=ok dur=\(ms)ms")
                continue
            }

            if event == "wallpaper_stream" {
                // Never comes back once the stream runs (NativeHostWallpaper.swift).
                let json = (try? JSONSerialization.jsonObject(with: messageData) as? [String: Any]) ?? [:]
                let reason = streamWallpaper(json)
                writeError(reason)
                log("event=\(event) error=\(truncate(reason, 200))")
                continue
            }

            let outcome = dispatch(messageData: messageData, cachedSocket: &cachedSocket)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            switch outcome {
            case .ok(let payload):
                writeResult(payload)
                log("event=\(event) ok dur=\(ms)ms")
            case .error(let reason):
                writeError(reason)
                log("event=\(event) error=\(truncate(reason, 200)) dur=\(ms)ms")
            }
        }
    }

    // MARK: - Dispatch

    private enum Outcome {
        case ok(Any)
        case error(String)
    }

    private static func dispatch(messageData: Data, cachedSocket: inout String?) -> Outcome {
        guard let json = try? JSONSerialization.jsonObject(with: messageData) as? [String: Any] else {
            return .error("Invalid JSON in message.")
        }
        guard let event = json["event"] as? String else {
            return .error("Missing 'event' field.")
        }

        // Resolve socket (cached, but verify by attempting to connect).
        let client: Client
        do {
            client = try connectControlSocket(cached: &cachedSocket)
        } catch {
            return .error("Orchestrator app is not running")
        }

        // X drafts: 1:1 event → command.
        if let xReq = xDraftRequest(event: event, json: json) {
            do {
                let resp = try client.request(xReq)
                return resp.ok ? .ok(resp.result?.value ?? NSNull()) : .error(resp.error ?? "unknown server error")
            } catch {
                cachedSocket = nil
                return .error("Orchestrator app is not running")
            }
        }

        let req: Request
        switch event {
        case "password_search":
            let query = (json["query"] as? String) ?? (json["text"] as? String) ?? ""
            // mode: "url" (default) or "keyword" — forwarded to the server-
            // side filter. See ControlServer.passwordSearch for semantics.
            var args: [String: AnyCodable] = ["query": AnyCodable(query)]
            if let mode = json["mode"] as? String, !mode.isEmpty {
                args["mode"] = AnyCodable(mode)
            }
            req = Request(cmd: "password_search", args: args)
        case "password_fill":
            guard let entryID = (json["entry_id"] as? String) ?? (json["text"] as? String),
                  !entryID.isEmpty else {
                return .error("Missing 'entry_id' field.")
            }
            req = Request(cmd: "password_fill", args: ["entry_id": AnyCodable(entryID)])
        case "password_save":
            // Browser may send fields at the top level OR wrap them in a
            // `data` object — accept either to mirror SecondMe's shape.
            let source: [String: Any] = (json["data"] as? [String: Any]) ?? json
            var args: [String: AnyCodable] = [:]
            if let s = source["title"] as? String { args["title"] = AnyCodable(s) }
            if let s = source["password"] as? String { args["password"] = AnyCodable(s) }
            if let s = source["username"] as? String { args["username"] = AnyCodable(s) }
            if let s = source["url"] as? String { args["url"] = AnyCodable(s) }
            req = Request(cmd: "password_save", args: args)
        default:
            return .error("Unknown event type: \(event)")
        }

        do {
            let resp = try client.request(req)
            if resp.ok {
                return .ok(resp.result?.value ?? NSNull())
            } else {
                return .error(resp.error ?? "unknown server error")
            }
        } catch {
            // The cached socket may have gone stale (project closed mid-
            // session). Drop it so the next event rescans.
            cachedSocket = nil
            return .error("Orchestrator app is not running")
        }
    }

    private static func parseEvent(_ data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json["event"] as? String
    }

    // MARK: - Socket discovery

    /// Connect to one of the per-project control sockets. The CLAUDE.md
    /// "global default socket" `~/Library/Application Support/Orchestrator/control.sock`
    /// is **not** bound by the current architecture — every open project
    /// has its own listener at `…/Orchestrator/sockets/<8hex>.sock`. The
    /// vault VM is global (one instance per app), so any reachable
    /// project socket can serve `password_*` requests.
    static func connectControlSocket(cached: inout String?) throws -> Client {
        if let path = cached, let c = try? Client(socketPath: path) {
            return c
        }
        cached = nil
        let candidates = listProjectSockets()
        for path in candidates {
            if let c = try? Client(socketPath: path) {
                cached = path
                return c
            }
        }
        // Last-ditch: the legacy global path. Will fail today (nothing
        // listens), but cheap to try and forward-compat with a future
        // rebind.
        if let c = try? Client(socketPath: SocketPath.default()) {
            cached = SocketPath.default()
            return c
        }
        throw NativeHostError.appNotRunning
    }

    static func listProjectSockets() -> [String] {
        let fm = FileManager.default
        let base = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )) ?? fm.homeDirectoryForCurrentUser
        let dir = base
            .appendingPathComponent("Orchestrator", isDirectory: true)
            .appendingPathComponent("sockets", isDirectory: true)
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else {
            return []
        }
        return names
            .filter { $0.hasSuffix(".sock") }
            .map { dir.appendingPathComponent($0).path }
    }

    enum NativeHostError: Error { case appNotRunning }

    // MARK: - Wire format

    /// 4-byte little-endian uint32 length prefix + JSON payload (max 1 MiB).
    /// Returns `nil` on EOF or any malformed prefix; caller exits cleanly.
    static func readMessage(stdin handle: FileHandle = .standardInput) -> Data? {
        let lengthData = handle.readData(ofLength: 4)
        if lengthData.isEmpty { return nil } // clean EOF
        guard lengthData.count == 4 else { return nil }
        let length = lengthData.withUnsafeBytes { raw -> UInt32 in
            // Manifest wire format is little-endian, regardless of host
            // byte order. macOS x86_64 / arm64 both happen to be LE, but
            // pin this so a bigger refactor doesn't accidentally swap.
            let b0 = UInt32(raw.load(fromByteOffset: 0, as: UInt8.self))
            let b1 = UInt32(raw.load(fromByteOffset: 1, as: UInt8.self))
            let b2 = UInt32(raw.load(fromByteOffset: 2, as: UInt8.self))
            let b3 = UInt32(raw.load(fromByteOffset: 3, as: UInt8.self))
            return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
        }
        guard length > 0, length <= 1_048_576 else { return nil }

        var buffer = Data()
        buffer.reserveCapacity(Int(length))
        while buffer.count < Int(length) {
            let chunk = handle.readData(ofLength: Int(length) - buffer.count)
            if chunk.isEmpty { return nil } // truncated
            buffer.append(chunk)
        }
        return buffer
    }

    static func writeMessage(_ data: Data, stdout handle: FileHandle = .standardOutput) {
        var lengthLE = UInt32(data.count).littleEndian
        let lengthData = withUnsafeBytes(of: &lengthLE) { Data($0) }
        // Chrome gone (EPIPE) or a full disk: the old `write(_:)` raises an
        // Objective-C exception and aborts; the host just ends instead.
        do {
            try handle.write(contentsOf: lengthData)
            try handle.write(contentsOf: data)
        } catch {
            exit(0)
        }
    }

    private static func writeResult(_ value: Any) {
        let payload: [String: Any]
        if let dict = value as? [String: Any] {
            payload = ["result": dict]
        } else if let arr = value as? [Any] {
            payload = ["result": arr]
        } else if value is NSNull {
            payload = ["result": NSNull()]
        } else if let s = value as? String {
            payload = ["result": s]
        } else {
            payload = ["result": "\(value)"]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            writeError("Failed to serialise response.")
            return
        }
        if data.count > 1_048_576 {
            writeError("Response too large (over 1MB): \(data.count) bytes")
            return
        }
        writeMessage(data)
    }

    private static func writeError(_ message: String) {
        let payload: [String: Any] = ["error": message]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []) else { return }
        writeMessage(data)
    }

    // MARK: - Logging

    static func log(_ line: String) {
        let iso = ISO8601DateFormatter().string(from: Date())
        let pid = ProcessInfo.processInfo.processIdentifier
        let full = "[\(iso)] pid=\(pid) \(line)\n"
        let logPath = nativeHostLogPath()
        if let fp = fopen(logPath, "a") {
            fputs(full, fp)
            fclose(fp)
        }
    }

    static func nativeHostLogPath() -> String {
        return (LogPath.dir() as NSString).appendingPathComponent("orc-native-host.log")
    }

    private static func truncate(_ s: String, _ n: Int) -> String {
        if s.count <= n { return s }
        return String(s.prefix(n)) + "…"
    }
}
