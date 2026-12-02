import Foundation

// MARK: - Project-scoped control protocol
//
// Every `ClientConnection` is accepted on a listener that belongs to exactly
// one `RootProject`. The accepting listener stamps the connection with that
// project's id, and every command handler in `ControlServer` filters by
// that id for its entire lifetime. The project context is NEVER read from
// the request payload — clients cannot cross projects by asserting a
// different `project_path` or a foreign session UUID.
//
// This means, for every command below:
//   • `list_terminals` / `list_agents` return only sessions in the
//     connection's project.
//   • `send_message` / `send_agent_message` / `send_templated_message`
//     resolve `to` only within the project, and hard-reject explicit UUIDs
//     that belong to a session in a different project.
//   • `subscribe` refuses to attach to a session outside the project.
//   • PRD / Template / Subagent commands reject any explicit `project_path`
//     arg whose value doesn't equal the connection's project root.
//   • No command exposes other projects' existence — isolation is absolute
//     (PRD FR-11).
//
// The wire format (Request / Response / Event) is unchanged from the
// single-socket era; only the routing invariant is new.

/// The Application Support subdirectory this process should use.
///
/// Resolution order:
///   1. The `ORCHESTRATOR_APP_SUPPORT_NAMESPACE` env var, if set to a safe
///      value. This is the **test seam** — `swift test` runs under the
///      `xctest` harness, whose `Bundle.main` is NOT an Orchestrator bundle,
///      so the `CFBundleName` path below can't redirect it. A test process
///      sets this var and all four persistence roots (state.json, sockets,
///      logs, vault) redirect together, away from the live `Orchestrator`
///      tree. The GUI app never sets it.
///   2. The running bundle's `CFBundleName`, when it's one of the
///      expected literals (`AppFlavor.bundleNames`).
///   3. `"Orchestrator"` fallback (e.g. `swift run`, the `orc` CLI launched
///      directly) so dev-loop behavior stays identical for the live app.
///
/// Why this matters: a sibling `OrchestratorTest.app` carries
/// `CFBundleName = OrchestratorTest`; on launch every persistence helper
/// lands under `~/Library/Application Support/OrchestratorTest/` instead of
/// the live `Orchestrator` tree. The env override extends that same
/// isolation to the unit-test process, which the bundle name alone cannot
/// reach. Past incident: an OrchestratorCore unit test that built a real
/// `TerminalStore`/`ControlServer` ran against the live namespace and
/// overwrote the user's `state.json` — this seam exists so a test can
/// never do that again.
public enum AppSupportNamespace {
    /// Env var a test process sets to redirect ALL persistence roots.
    public static let overrideEnvVar = "ORCHESTRATOR_APP_SUPPORT_NAMESPACE"

    public static var name: String {
        // 1. Explicit env override (the test seam). Validated against a
        //    conservative charset so a stray/hostile value can't escape the
        //    Application Support directory via `/` or `..`.
        if let override = ProcessInfo.processInfo.environment[overrideEnvVar],
           isSafeNamespace(override) {
            return override
        }
        // 2. The running bundle's CFBundleName. Honor only the expected
        //    literals — protects against an unrelated host process (e.g. a
        //    test harness, Xcode previews) picking up a stray bundle name
        //    that would silently shard our state.
        if let bundleName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String,
           AppFlavor.bundleNames.contains(bundleName) {
            return bundleName
        }
        // 3. Fallback.
        return "Orchestrator"
    }

    /// A namespace must be a single non-empty path component made of
    /// `[A-Za-z0-9._-]` — no slashes, no `..`, so it can only ever name a
    /// direct child of `Application Support`.
    static func isSafeNamespace(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != ".." else { return false }
        let allowed = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}

public enum SocketPath {
    public static func `default`() -> String {
        let fm = FileManager.default
        let base = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.homeDirectoryForCurrentUser
        let dir = base.appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("control.sock").path
    }
}

public enum LogPath {
    /// `~/Library/Application Support/<AppName>/logs` where `<AppName>`
    /// is `AppSupportNamespace.name` — `Orchestrator` for the live app,
    /// `OrchestratorTest` for the sibling test bundle.
    public static func dir() -> String {
        let fm = FileManager.default
        let base = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.homeDirectoryForCurrentUser
        let dir = base
            .appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("logs", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    /// Logs from the in-bundle `orc mcp` subprocess (one process per Claude
    /// terminal). All instances append to the same file; lines are timestamped
    /// and tagged with pid + session id, so interleaving is readable.
    public static func mcpLog() -> String {
        return (dir() as NSString).appendingPathComponent("orc-mcp.log")
    }

    /// Logs from the GUI app itself (one process). Currently fed by `Log.info`.
    public static func appLog() -> String {
        return (dir() as NSString).appendingPathComponent("orchestrator.log")
    }
}

public struct ChannelMessage: Codable, Equatable {
    public var id: String
    public var from: String
    public var fromSessionID: UUID?
    public var to: String
    public var toSessionIDs: [UUID]
    public var type: String
    public var content: String
    public var replyTo: String?
    public var timestamp: String

    public init(id: String, from: String, fromSessionID: UUID?, to: String, toSessionIDs: [UUID], type: String, content: String, replyTo: String? = nil, timestamp: String) {
        self.id = id
        self.from = from
        self.fromSessionID = fromSessionID
        self.to = to
        self.toSessionIDs = toSessionIDs
        self.type = type
        self.content = content
        self.replyTo = replyTo
        self.timestamp = timestamp
    }

    public var dictRepresentation: [String: Any] {
        var d: [String: Any] = [
            "id": id,
            "from": from,
            "to": to,
            "to_session_ids": toSessionIDs.map(\.uuidString),
            "type": type,
            "content": content,
            "timestamp": timestamp,
        ]
        if let fromSessionID { d["from_session_id"] = fromSessionID.uuidString }
        if let replyTo { d["reply_to"] = replyTo }
        return d
    }
}

public struct SessionInfo: Codable, Equatable {
    public var id: UUID
    public var title: String
    public var cwd: String?
    public var parent: UUID?
    public var isRunning: Bool

    public init(id: UUID, title: String, cwd: String?, parent: UUID?, isRunning: Bool) {
        self.id = id
        self.title = title
        self.cwd = cwd
        self.parent = parent
        self.isRunning = isRunning
    }
}

public struct Request: Codable, Sendable {
    public var id: String
    public var cmd: String
    public var args: [String: AnyCodable]?

    public init(id: String = UUID().uuidString, cmd: String, args: [String: AnyCodable]? = nil) {
        self.id = id
        self.cmd = cmd
        self.args = args
    }
}

public struct Response: Codable, Sendable {
    public var id: String
    public var ok: Bool
    public var result: AnyCodable?
    public var error: String?

    public init(id: String, ok: Bool, result: AnyCodable? = nil, error: String? = nil) {
        self.id = id
        self.ok = ok
        self.result = result
        self.error = error
    }
}

public struct Event: Codable, Sendable {
    public var event: String
    public var data: AnyCodable

    public init(event: String, data: AnyCodable) {
        self.event = event
        self.data = data
    }
}

public enum Envelope: Codable {
    case request(Request)
    case response(Response)
    case event(Event)

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let e = try? container.decode(Event.self), !e.event.isEmpty {
            self = .event(e)
            return
        }
        if let r = try? container.decode(Response.self), !r.id.isEmpty, r.result != nil || r.error != nil || !r.ok {
            self = .response(r)
            return
        }
        let r = try container.decode(Request.self)
        self = .request(r)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .request(let r): try container.encode(r)
        case .response(let r): try container.encode(r)
        case .event(let e): try container.encode(e)
        }
    }
}

/// Holds only what JSON decodes to (Bool, Int, Double, String, NSNull,
/// and arrays / dictionaries of those): immutable values, so sharing one
/// across tasks is safe.
public struct AnyCodable: Codable, @unchecked Sendable {
    public let value: Any

    public init(_ value: Any) { self.value = value }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { value = NSNull() }
        else if let b = try? c.decode(Bool.self) { value = b }
        else if let i = try? c.decode(Int.self) { value = i }
        else if let d = try? c.decode(Double.self) { value = d }
        else if let s = try? c.decode(String.self) { value = s }
        else if let a = try? c.decode([AnyCodable].self) { value = a.map(\.value) }
        else if let o = try? c.decode([String: AnyCodable].self) {
            value = o.mapValues(\.value)
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "AnyCodable: unknown type")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch value {
        case is NSNull: try c.encodeNil()
        // Before Bool/Int/Double: an NSNumber (anything from
        // JSONSerialization) holding 0 or 1 also matches `as Bool`, which
        // sent offsets and counts out as false/true. Swift's own Bool, Int
        // and Double bridge to NSNumber too, keeping their kind.
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { try c.encode(n.boolValue) }
            else if CFNumberIsFloatType(n) { try c.encode(n.doubleValue) }
            else { try c.encode(n.int64Value) }
        case let s as String: try c.encode(s)
        case let a as [Any]: try c.encode(a.map(AnyCodable.init))
        case let o as [String: Any]: try c.encode(o.mapValues(AnyCodable.init))
        default:
            let ctx = EncodingError.Context(codingPath: c.codingPath, debugDescription: "AnyCodable: cannot encode \(type(of: value))")
            throw EncodingError.invalidValue(value, ctx)
        }
    }
}

public extension AnyCodable {
    var string: String? { value as? String }
    var int: Int? { value as? Int }
    /// JSON-decoded numerics arrive as `Int` when they have no
    /// fractional part and `Double` otherwise. `double` widens
    /// both forms to `Double` so callers don't have to branch.
    var double: Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        return nil
    }
    var bool: Bool? { value as? Bool }
    var dict: [String: Any]? { value as? [String: Any] }

    func uuid(_ key: String) -> UUID? {
        guard let d = dict, let s = d[key] as? String else { return nil }
        return UUID(uuidString: s)
    }

    func str(_ key: String) -> String? {
        guard let d = dict else { return nil }
        return d[key] as? String
    }
}
