import Combine
import Foundation
import OrchestratorCore
import OrchestratorShared

/// Settings → iPhone → Away from home: this Mac joins the user's tailnet
/// with an embedded Tailscale node (`TailnetNode`), listens there on
/// `tailnetPort` and forwards every connection to the phone link's own
/// listener on loopback. Paired phones learn the Mac's tailnet address from
/// `PhoneLinkHub.remoteEndpoint` and dial it through their own embedded node
/// when they aren't on the Mac's network. See CLAUDE.md here.
///
/// Off until the user turns it on (`enabledKey`); signing in opens
/// Tailscale's login page. The node's key and login live in
/// `<App Support>/<namespace>/tailscale/`, so the address stays the same
/// across launches. Nothing here runs on the main thread except state.
@MainActor
public final class PhoneLinkRemote: ObservableObject {
    public static let shared = PhoneLinkRemote()

    public enum State: Equatable {
        case off
        case starting
        /// Waiting for the user to sign in at `url` (nil until Tailscale has one).
        case needsLogin(URL?)
        case running(ip: String, tailnet: String?, dnsName: String?)
        case failed(String)
    }

    /// The tailnet port the Mac listens on (TCP, on its tailnet address only).
    public static let tailnetPort: UInt16 = 47_611
    static let enabledKey = "OrchestratorPhoneLinkRemoteEnabled"

    @Published public private(set) var state: State = .off
    @Published public private(set) var enabled: Bool
    /// Tailscale's health warnings while running (key expiry, no DERP, …).
    @Published public private(set) var health: [String] = []

    private var node: TailnetNode?
    private var listener: Int32?
    private var pollTask: Task<Void, Never>?
    private var hubWatch: AnyCancellable?
    private var started = false
    /// Bumped on every bring-up and tear-down, so a late result from an old
    /// node never lands on a new one.
    private var generation = 0
    private nonisolated let hubPort = PortBox()

    private init() {
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    /// Once at launch, after `PhoneLinkHub.shared.start()`.
    public func start() {
        guard !started else { return }
        started = true
        let box = hubPort
        hubWatch = PhoneLinkHub.shared.$listenerState.sink { state in
            if case .listening(let port) = state { box.set(port) } else { box.set(nil) }
        }
        if enabled { bringUp() }
    }

    public func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { bringUp() } else { tearDown() }
    }

    /// Leave the tailnet and forget this Mac's login: the next turn-on signs
    /// in again and gets a new address (paired phones learn it at their next
    /// connection at home or over the old route).
    public func signOut() {
        tearDown()
        enabled = false
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
        let dir = Self.stateDirectory
        Task.detached { try? FileManager.default.removeItem(at: dir) }
    }

    /// Start again after a failure.
    public func retry() {
        guard enabled else { return }
        tearDown()
        bringUp()
    }

    // MARK: - Node

    static var stateDirectory: URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("tailscale", isDirectory: true)
    }

    private func bringUp() {
        guard node == nil else { return }
        generation += 1
        let gen = generation
        state = .starting
        let dir = Self.stateDirectory
        let host = TailnetNode.hostname(deviceName: PhoneLinkHub.shared.macName, suffix: AppFlavor.isLab ? "-lab" : "")
        let log = URL(fileURLWithPath: LogPath.dir()).appendingPathComponent("tailscale.log")
        Task.detached {
            do {
                let node = try TailnetNode(directory: dir, hostname: host, logFile: log)
                try node.start()
                await self.nodeStarted(node, generation: gen)
            } catch {
                await self.nodeFailed(error.localizedDescription, generation: gen)
            }
        }
    }

    private func nodeStarted(_ started: TailnetNode, generation gen: Int) {
        guard gen == generation else { Task.detached { started.close() }; return }
        node = started
        Log.info("PhoneLinkRemote: node started (\(Self.stateDirectory.path))")
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let status = await Task.detached { started.status() }.value
                guard !Task.isCancelled, gen == self.generation else { return }
                let running = self.apply(status, node: started, generation: gen)
                try? await Task.sleep(nanoseconds: running ? 5_000_000_000 : 1_000_000_000)
            }
        }
    }

    private func nodeFailed(_ message: String, generation gen: Int) {
        guard gen == generation else { return }
        Log.info("PhoneLinkRemote: node failed — \(message)")
        state = .failed(message)
    }

    /// Fold one status reading into `state`; true while running.
    private func apply(_ status: TailnetNode.Status?, node: TailnetNode, generation gen: Int) -> Bool {
        guard let status else { return false }
        health = status.health
        if status.needsLogin {
            if state != .needsLogin(status.authURL) { state = .needsLogin(status.authURL) }
            PhoneLinkHub.shared.setRemoteEndpoint(nil)
            return false
        }
        guard status.isRunning, let ip = status.ipv4 else {
            if case .running = state { state = .starting }
            return false
        }
        let next = State.running(ip: ip, tailnet: status.tailnetName, dnsName: status.dnsName)
        if state != next {
            state = next
            Log.info("PhoneLinkRemote: running as \(ip) on \(status.tailnetName ?? "?")")
        }
        if listener == nil { openListener(node: node, generation: gen) }
        if listener != nil {
            PhoneLinkHub.shared.setRemoteEndpoint(LinkRemoteEndpoint(host: ip, port: Self.tailnetPort))
        }
        return true
    }

    /// Listen on the tailnet and forward each connection to the hub's port.
    private func openListener(node: TailnetNode, generation gen: Int) {
        let port = Self.tailnetPort
        let box = hubPort
        listener = -1 // opening
        Task.detached {
            do {
                let fd = try node.listen(port: port)
                await self.listenerOpened(fd, generation: gen)
                let thread = Thread {
                    while let conn = TailnetNode.accept(fd) {
                        guard let hub = box.get(), let local = TailnetPipe.connectLoopback(port: hub) else {
                            Darwin.close(conn)
                            continue
                        }
                        TailnetPipe.splice(conn, local, label: "phone-link tailnet")
                    }
                    Darwin.close(fd)
                }
                thread.name = "phone-link tailnet accept"
                thread.start()
            } catch {
                await self.listenerFailed(error.localizedDescription, generation: gen)
            }
        }
    }

    private func listenerOpened(_ fd: Int32, generation gen: Int) {
        guard gen == generation else { TailnetPipe.shutdownSocket(fd); return }
        listener = fd
    }

    private func listenerFailed(_ message: String, generation gen: Int) {
        guard gen == generation else { return }
        listener = nil
        Log.info("PhoneLinkRemote: listen on the tailnet failed — \(message)")
        state = .failed("Couldn't listen on the tailnet: \(message)")
    }

    private func tearDown() {
        generation += 1
        pollTask?.cancel()
        pollTask = nil
        if let fd = listener, fd >= 0 { TailnetPipe.shutdownSocket(fd) }
        listener = nil
        if let node {
            Task.detached { node.close() }
        }
        node = nil
        health = []
        state = .off
        PhoneLinkHub.shared.setRemoteEndpoint(nil)
    }
}

/// The hub's port, read on the accept thread.
private final class PortBox: @unchecked Sendable {
    private let lock = NSLock()
    private var port: UInt16?

    func set(_ value: UInt16?) {
        lock.lock()
        port = value
        lock.unlock()
    }

    func get() -> UInt16? {
        lock.lock()
        defer { lock.unlock() }
        return port
    }
}
