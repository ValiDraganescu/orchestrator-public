import CTailscale
import Foundation

/// One Tailscale node inside this process: libtailscale (Go `tsnet`, built by
/// `scripts/build-libtailscale.sh`) behind a small Swift face. It joins the
/// user's tailnet entirely in userspace: no VPN, no Network Extension, no
/// Tailscale app. Shared with the iPhone app by file path, so it imports only
/// Foundation and the C module.
///
/// Every call that touches the network can block (start, listen, dial,
/// accept): call them off the main thread. The node keeps its key and login
/// in `directory`, so its tailnet address stays the same across launches.
public final class TailnetNode: @unchecked Sendable {
    /// What `tailscale_status_json` says (the LocalAPI's `ipnstate.Status`),
    /// reduced to what the app shows.
    public struct Status: Equatable, Sendable {
        /// `NoState`, `NeedsLogin`, `NeedsMachineAuth`, `Stopped`, `Starting`, `Running`.
        public var backendState: String
        /// The login page while the node needs a login.
        public var authURL: URL?
        public var ips: [String]
        /// The tailnet's name (the account's, e.g. an email or an org domain).
        public var tailnetName: String?
        /// This node's MagicDNS name, without the trailing dot.
        public var dnsName: String?
        /// Tailscale's health warnings, as it words them.
        public var health: [String]

        public var ipv4: String? { ips.first { !$0.contains(":") } }
        public var isRunning: Bool { backendState == "Running" }
        public var needsLogin: Bool { backendState == "NeedsLogin" || backendState == "NeedsMachineAuth" }

        public static func parse(_ data: Data) -> Status? {
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let state = root["BackendState"] as? String ?? "NoState"
            let auth = (root["AuthURL"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
            let ips = root["TailscaleIPs"] as? [String] ?? []
            let tailnet = (root["CurrentTailnet"] as? [String: Any])?["Name"] as? String
            var dns = (root["Self"] as? [String: Any])?["DNSName"] as? String
            if let d = dns, d.hasSuffix(".") { dns = String(d.dropLast()) }
            let health = root["Health"] as? [String] ?? []
            return Status(backendState: state, authURL: auth, ips: ips,
                          tailnetName: tailnet?.isEmpty == true ? nil : tailnet,
                          dnsName: dns?.isEmpty == true ? nil : dns, health: health)
        }
    }

    public struct NodeError: Error, LocalizedError, Sendable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// A tailnet hostname from a device name: `orchestrator-<slug>`, plus
    /// `suffix` (the Mac's Lab adds `-lab`).
    public static func hostname(deviceName: String, suffix: String = "") -> String {
        let slug = deviceName.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
            .reduce(into: "") { out, c in if !(c == "-" && out.hasSuffix("-")) { out.append(c) } }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let base = slug.isEmpty ? "orchestrator" : "orchestrator-\(slug.prefix(40))"
        return base + suffix
    }

    private let handle: tailscale
    private let lock = NSLock()
    private var closed = false
    private let logHandle: FileHandle?

    /// `logFile` nil discards tsnet's log. Log upload to Tailscale is compiled
    /// out of the library (`ts_omit_logtail`), so the log only ever goes here.
    public init(directory: URL, hostname: String, logFile: URL?) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        handle = tailscale_new()
        var log: FileHandle?
        if let logFile {
            if !FileManager.default.fileExists(atPath: logFile.path) {
                FileManager.default.createFile(atPath: logFile.path, contents: nil)
            }
            log = try? FileHandle(forWritingTo: logFile)
            _ = try? log?.seekToEnd()
        }
        logHandle = log
        try check(tailscale_set_dir(handle, directory.path))
        try check(tailscale_set_hostname(handle, hostname))
        // Go wraps the fd in an os.File that closes it when collected: hand
        // it a dup of its own so that never closes ours.
        try check(tailscale_set_logfd(handle, log.map { dup($0.fileDescriptor) } ?? -1))
    }

    deinit {
        close()
        try? logHandle?.close()
    }

    /// Connect to the tailnet without waiting for it to be usable. A node
    /// with no login starts an interactive one: `status().authURL`.
    public func start() throws {
        try check(tailscale_start(handle))
    }

    public func status() -> Status? {
        var out: UnsafeMutablePointer<CChar>?
        guard tailscale_status_json(handle, &out) == 0, let out else { return nil }
        defer { free(out) }
        return Status.parse(Data(bytes: out, count: strlen(out)))
    }

    /// A listener on this node's tailnet addresses. Accept with `accept`;
    /// stop it with `TailnetPipe.shutdown` then `Darwin.close`.
    public func listen(port: UInt16) throws -> Int32 {
        var listener: tailscale_listener = 0
        try check(tailscale_listen(handle, "tcp", ":\(port)", &listener))
        return listener
    }

    /// The next incoming connection (a socket you read and write), or nil
    /// once the listener or the node is closed.
    public static func accept(_ listener: Int32) -> Int32? {
        var conn: tailscale_conn = 0
        return tailscale_accept(listener, &conn) == 0 ? conn : nil
    }

    /// A TCP connection to `host:port` on the tailnet (a socket).
    public func dial(host: String, port: UInt16) throws -> Int32 {
        var conn: tailscale_conn = 0
        try check(tailscale_dial(handle, "tcp", "\(host):\(port)", &conn))
        return conn
    }

    /// Leave the tailnet. The login stays in the directory.
    public func close() {
        lock.lock()
        let wasClosed = closed
        closed = true
        lock.unlock()
        if !wasClosed { _ = tailscale_close(handle) }
    }

    private func check(_ rc: Int32) throws {
        guard rc == 0 else { throw NodeError(message: lastError()) }
    }

    private func lastError() -> String {
        var buf = [CChar](repeating: 0, count: 1024)
        _ = tailscale_errmsg(handle, &buf, buf.count)
        let message = String(cString: buf)
        return message.isEmpty ? "Tailscale call failed" : message
    }
}
