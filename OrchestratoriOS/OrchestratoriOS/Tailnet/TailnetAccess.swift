import Foundation
import Network
import UIKit

/// Away from home on the iPhone: an embedded Tailscale node (`TailnetNode`,
/// shared from `Sources/OrchestratorTailnet/`) that lets `LinkClient` reach
/// the Mac at its tailnet address when the phone isn't on the Mac's network.
/// No Tailscale app and no VPN: the node runs inside this app, in userspace,
/// so it only works while the app runs (open, or awake for a background
/// refresh). The link's TLS-PSK and `meta/kex` run inside the tunnel as they
/// do on Wi-Fi.
///
/// Off until the user turns it on (the Away from Home tab); signing
/// in opens Tailscale's login page. The node's key and login stay in
/// `Application Support/tailscale/`, kept out of backups.
@MainActor
final class TailnetAccess: ObservableObject {
    enum State: Equatable {
        case off
        case starting
        case needsLogin(URL?)
        case running(ip: String, tailnet: String?)
        case failed(String)
    }

    @Published private(set) var state: State = .off
    @Published private(set) var enabled: Bool

    static let enabledKey = "OrchestratorTailnetEnabled"

    /// What `LinkClient` calls (off the main actor) to get a local endpoint
    /// that leads to the Mac over the tailnet.
    nonisolated let engine = TailnetEngine()
    private var pollTask: Task<Void, Never>?
    private var generation = 0
    private var lastRestart = Date.distantPast

    init() {
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        engine.onDialFailed = { [weak self] in
            Task { @MainActor in self?.restartAfterFailure() }
        }
        if enabled { bringUp() }
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { bringUp() } else { tearDown() }
    }

    /// Leave the tailnet and delete this phone's Tailscale login.
    func signOut() {
        tearDown()
        enabled = false
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
        let dir = Self.stateDirectory
        Task.detached { try? FileManager.default.removeItem(at: dir) }
    }

    func retry() {
        guard enabled else { return }
        tearDown()
        bringUp()
    }

    /// Back in the foreground: iOS may have torn the node's sockets down
    /// while the app was suspended. Restart it when it no longer says Running.
    func becameActive() {
        guard enabled else { return }
        guard let node = engine.current() else { bringUp(); return }
        Task {
            let running = await Task.detached { node.status()?.isRunning ?? false }.value
            if !running, case .running = self.state { self.retry() }
        }
    }

    // MARK: - Node

    static var stateDirectory: URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("tailscale", isDirectory: true)
    }

    private func bringUp() {
        guard engine.current() == nil else { return }
        generation += 1
        let gen = generation
        state = .starting
        let dir = Self.stateDirectory
        let host = TailnetNode.hostname(deviceName: UIDevice.current.name)
        Task.detached {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                // The node key is this phone's identity on the tailnet: a
                // restored backup must not clone it onto another phone.
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var excluded = dir
                try? excluded.setResourceValues(values)
                let node = try TailnetNode(directory: dir, hostname: host, logFile: nil)
                try node.start()
                await self.nodeStarted(node, generation: gen)
            } catch {
                await self.nodeFailed(error.localizedDescription, generation: gen)
            }
        }
    }

    private func nodeStarted(_ node: TailnetNode, generation gen: Int) {
        guard gen == generation else { Task.detached { node.close() }; return }
        engine.set(node)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let status = await Task.detached { node.status() }.value
                guard let self, !Task.isCancelled, gen == self.generation else { return }
                let running = self.apply(status)
                try? await Task.sleep(nanoseconds: running ? 10_000_000_000 : 1_000_000_000)
            }
        }
    }

    private func nodeFailed(_ message: String, generation gen: Int) {
        guard gen == generation else { return }
        Log.info("TailnetAccess: node failed — \(message)")
        state = .failed(message)
    }

    private func apply(_ status: TailnetNode.Status?) -> Bool {
        guard let status else { return false }
        if status.needsLogin {
            if state != .needsLogin(status.authURL) { state = .needsLogin(status.authURL) }
            return false
        }
        guard status.isRunning, let ip = status.ipv4 else { return false }
        let next = State.running(ip: ip, tailnet: status.tailnetName)
        if state != next { state = next }
        return true
    }

    /// A dial to the Mac failed: the node may be stale after a suspension.
    /// Restart it, at most once a minute.
    private func restartAfterFailure() {
        guard enabled, case .running = state, Date().timeIntervalSince(lastRestart) > 60 else { return }
        lastRestart = Date()
        Log.info("TailnetAccess: dial failed, restarting the node")
        retry()
    }

    private func tearDown() {
        generation += 1
        pollTask?.cancel()
        pollTask = nil
        if let node = engine.current() {
            engine.set(nil)
            Task.detached { node.close() }
        }
        state = .off
    }
}

/// The node behind a lock, and the route `LinkClient` calls from its actor:
/// dial the Mac on the tailnet, then hand `NWConnection` a one-shot loopback
/// listener whose one connection is spliced onto that dial.
final class TailnetEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var node: TailnetNode?
    var onDialFailed: (@Sendable () -> Void)?

    func set(_ new: TailnetNode?) {
        lock.lock()
        node = new
        lock.unlock()
    }

    func current() -> TailnetNode? {
        lock.lock()
        defer { lock.unlock() }
        return node
    }

    func route(_ remote: LinkRemoteEndpoint) async -> NWEndpoint? {
        guard let node = current() else { return nil }
        // A node started a moment ago (foreground, background refresh) needs
        // a few seconds to reach the tailnet.
        var running = false
        for _ in 0..<24 {
            if await Task.detached(operation: { node.status()?.isRunning ?? false }).value {
                running = true
                break
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        guard running else { return nil }
        let endpoint = await Self.forward(node: node, to: remote, timeout: 8)
        if endpoint == nil { onDialFailed?() }
        return endpoint
    }

    private static func forward(node: TailnetNode, to remote: LinkRemoteEndpoint,
                                timeout: TimeInterval) async -> NWEndpoint? {
        await withCheckedContinuation { (cont: CheckedContinuation<NWEndpoint?, Never>) in
            let once = ResumeOnce(cont)
            // tailscale_dial has no timeout of its own: give up on it here and
            // close the connection if it turns up later.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume(nil) }
            let thread = Thread {
                guard let conn = try? node.dial(host: remote.host, port: remote.port) else {
                    once.resume(nil)
                    return
                }
                guard let (listener, port) = TailnetPipe.listenLoopback(),
                      let nwPort = NWEndpoint.Port(rawValue: port) else {
                    Darwin.close(conn)
                    once.resume(nil)
                    return
                }
                guard once.resume(.hostPort(host: "127.0.0.1", port: nwPort)) else {
                    Darwin.close(listener)
                    Darwin.close(conn)
                    return
                }
                guard let local = TailnetPipe.acceptOnce(listener, timeout: 10) else {
                    Darwin.close(conn)
                    return
                }
                TailnetPipe.splice(local, conn, label: "phone-link tailnet")
            }
            thread.name = "phone-link tailnet dial"
            thread.start()
        }
    }
}

/// Resumes a continuation once; later calls report false.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<NWEndpoint?, Never>?

    init(_ continuation: CheckedContinuation<NWEndpoint?, Never>) {
        self.continuation = continuation
    }

    @discardableResult
    func resume(_ value: NWEndpoint?) -> Bool {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        guard let cont else { return false }
        cont.resume(returning: value)
        return true
    }
}
