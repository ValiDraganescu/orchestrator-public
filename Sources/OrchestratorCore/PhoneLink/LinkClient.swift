import Combine
import Foundation
import Network
import Security

/// What the phone shows about its link to the Mac.
public enum LinkStatus: Equatable, Sendable {
    case unpaired
    case offline
    case connecting
    case online(macName: String)
    case error(String)
}

@MainActor
public final class LinkStatusModel: ObservableObject {
    @Published public private(set) var status: LinkStatus = .offline
    /// How the current connection is protected; nil while not online.
    /// `.legacy` = the Mac's Orchestrator predates forward secrecy.
    @Published public private(set) var security: LinkSecurity?
    /// The current connection goes over the tailnet (Away from home), not
    /// the local network. False while not online.
    @Published public private(set) var overTailnet = false
    /// The Mac has offered its tailnet address (its Away from home is on).
    @Published public private(set) var remoteOffered = false
    nonisolated init() {}

    func update(_ status: LinkStatus, security: LinkSecurity? = nil, overTailnet: Bool? = nil) {
        if self.status != status { self.status = status }
        let online: Bool = if case .online = status { true } else { false }
        let security: LinkSecurity? = online ? (security ?? self.security) : nil
        if self.security != security { self.security = security }
        let tailnet = online ? (overTailnet ?? self.overTailnet) : false
        if self.overTailnet != tailnet { self.overTailnet = tailnet }
    }

    func setRemoteOffered(_ offered: Bool) {
        if remoteOffered != offered { remoteOffered = offered }
    }
}

/// The phone's side of the link: connects to the paired Mac (Bonjour name
/// first, then the Mac's tailnet address through `setRemoteRoute` when it
/// has one, then the addresses from the pairing QR), says hello, and keeps
/// reconnecting with backoff while `connect` is in effect. No server in
/// between: the same network, or the user's tailnet (Away from home).
///
/// Requests from the Mac (`alarm/apply`) go to `setRequestHandler`; vault
/// changes from the Mac arrive on `vaultEvents`; `onlineEvents` fires after
/// every successful hello so callers can catch up.
public actor LinkClient: VaultSyncChannel {
    public struct Config: Equatable, Sendable {
        public var macID: String
        public var macName: String
        public var deviceID: String
        public var deviceName: String
        public var secret: Data
        public var port: UInt16?
        public var hosts: [String]
        /// The Mac's tailnet address, learned from its hello or a
        /// `meta/event`; nil while the Mac's Away from home is off.
        public var remote: LinkRemoteEndpoint?
        /// Off in tests (no Bonjour on loopback).
        public var useBonjour: Bool

        public init(macID: String, macName: String, deviceID: String, deviceName: String, secret: Data,
                    port: UInt16?, hosts: [String], remote: LinkRemoteEndpoint? = nil, useBonjour: Bool = true) {
            self.macID = macID
            self.macName = macName
            self.deviceID = deviceID
            self.deviceName = deviceName
            self.secret = secret
            self.port = port
            self.hosts = hosts
            self.remote = remote
            self.useBonjour = useBonjour
        }

        public init?(pairing: LinkPairingCode, deviceName: String) {
            guard let secret = pairing.secretData else { return nil }
            self.init(macID: pairing.macID, macName: pairing.macName, deviceID: pairing.deviceID,
                      deviceName: deviceName, secret: secret, port: pairing.port, hosts: pairing.hosts)
        }
    }

    public nonisolated let statusModel = LinkStatusModel()
    public nonisolated var vaultEvents: AsyncStream<VaultEvent> { eventBox.stream }
    public nonisolated var seedsEmptyHub: Bool { false }
    public nonisolated var onlineEvents: AsyncStream<Void> { onlineBox.stream }
    /// The config after the Mac changed something worth keeping (its tailnet
    /// address): the app saves it (`LinkPairingStorage.save`).
    public nonisolated var configChanges: AsyncStream<Config> { configBox.stream }

    /// Turns the Mac's tailnet address into a local endpoint to connect to
    /// (the phone's embedded Tailscale node behind a loopback forwarder), or
    /// nil when that route isn't available now (off, signed out, no tailnet).
    public typealias RemoteRoute = @Sendable (LinkRemoteEndpoint) async -> NWEndpoint?

    private nonisolated let eventBox = LinkEventStream<VaultEvent>()
    private nonisolated let onlineBox = LinkEventStream<Void>()
    private nonisolated let configBox = LinkEventStream<Config>()
    private var remoteRoute: RemoteRoute?
    /// Whether the phone is on a local network at all (Wi-Fi or wired):
    /// without one, Bonjour and the QR's LAN addresses can only time out.
    private nonisolated let pathMonitor = NWPathMonitor()
    private nonisolated let localNetwork = LinkLocalNetworkFlag()
    private let queue = DispatchQueue(label: "orchestrator.link.client")
    private var config: Config?
    private var peer: LinkPeer?
    private var isOnline = false
    private var wanted = false
    private var attempt = 0
    private var reconnectTask: Task<Void, Never>?
    private var connectTask: Task<Void, Never>?
    private var requestHandler: LinkPeer.RequestHandler?
    private let backoff: LinkBackoff
    private let attemptTimeout: TimeInterval

    public init(backoff: LinkBackoff = LinkBackoff(), attemptTimeout: TimeInterval = 6) {
        self.backoff = backoff
        self.attemptTimeout = attemptTimeout
        let flag = localNetwork
        pathMonitor.pathUpdateHandler = { path in
            flag.set(path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
        }
        pathMonitor.start(queue: DispatchQueue(label: "orchestrator.link.path"))
    }

    public func setRemoteRoute(_ route: RemoteRoute?) {
        remoteRoute = route
    }

    public func setRequestHandler(_ handler: @escaping LinkPeer.RequestHandler) {
        requestHandler = handler
    }

    public var connected: Bool { isOnline }

    // MARK: - Connect

    public func connect(_ config: Config) {
        self.config = config
        let offered = config.remote != nil
        Task { await statusModel.setRemoteOffered(offered) }
        wanted = true
        attempt = 0
        reconnectTask?.cancel()
        guard !isOnline else { return }
        startAttempt()
    }

    /// Try now instead of waiting out the backoff (app came to the
    /// foreground, background refresh). No-op when already online.
    public func reconnectNow() {
        guard wanted, !isOnline else { return }
        reconnectTask?.cancel()
        attempt = 0
        if connectTask == nil { startAttempt() }
    }

    /// Wait until online, up to `timeout`. True when connected.
    public func waitUntilOnline(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !isOnline, Date() < deadline {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return isOnline
    }

    public func disconnect() async {
        wanted = false
        reconnectTask?.cancel()
        connectTask?.cancel()
        connectTask = nil
        peer?.close()
        peer = nil
        isOnline = false
        await statusModel.update(config == nil ? .unpaired : .offline)
    }

    private func startAttempt() {
        connectTask = Task { [weak self] in
            await self?.runAttempt()
        }
    }

    private func runAttempt() async {
        defer { connectTask = nil }
        guard let config, wanted else { return }
        await statusModel.update(.connecting)
        let local = onLocalNetwork
        if local, let bonjour = Self.bonjourEndpoint(for: config) {
            if Task.isCancelled || !wanted { return }
            if await tryConnect(bonjour, config: config, overTailnet: false) { return }
        }
        // The tailnet before the QR's LAN addresses: away from home those can
        // only time out, and at home Bonjour has usually answered already.
        if let remote = config.remote, let route = remoteRoute {
            if Task.isCancelled || !wanted { return }
            if let endpoint = await route(remote), await tryConnect(endpoint, config: config, overTailnet: true) {
                return
            }
        }
        if local {
            for endpoint in Self.hostEndpoints(for: config) {
                if Task.isCancelled || !wanted { return }
                if await tryConnect(endpoint, config: config, overTailnet: false) { return }
            }
        }
        await statusModel.update(.offline)
        scheduleReconnect()
    }

    /// Wi-Fi or wired, or the path isn't known yet (assume yes).
    private nonisolated var onLocalNetwork: Bool { localNetwork.get() }

    static func endpoints(for config: Config) -> [NWEndpoint] {
        (bonjourEndpoint(for: config).map { [$0] } ?? []) + hostEndpoints(for: config)
    }

    static func bonjourEndpoint(for config: Config) -> NWEndpoint? {
        guard config.useBonjour else { return nil }
        return .service(name: config.macID, type: LinkTransport.serviceType, domain: "local.", interface: nil)
    }

    static func hostEndpoints(for config: Config) -> [NWEndpoint] {
        guard let port = config.port, let nwPort = NWEndpoint.Port(rawValue: port) else { return [] }
        return config.hosts.map { .hostPort(host: NWEndpoint.Host($0), port: nwPort) }
    }

    /// One endpoint: TLS up within `attemptTimeout`, then `meta/kex`
    /// (falls back to a plain hello on a Mac from before it), then hello.
    private func tryConnect(_ endpoint: NWEndpoint, config: Config, overTailnet: Bool) async -> Bool {
        let params = LinkTransport.parameters(keys: [(config.deviceID, config.secret)])
        let peer = LinkPeer(connection: NWConnection(to: endpoint, using: params), queue: queue)
        let ready = LinkReadyLatch()
        let handler = requestHandler ?? { env in
            throw LinkError(code: "unknown_verb", message: "\(env.stream)/\(env.type)")
        }
        peer.start(onState: { [weak self] state in
            switch state {
            case .ready:
                ready.finish(true)
            case .waiting:
                break
            case .closed:
                ready.finish(false)
                Task { await self?.peerClosed(peer) }
            }
        }, onRequest: handler, onEvent: { [weak self] env in
            if env.stream == LinkStream.meta, let notice = try? env.payload?.decode(LinkRemoteNotice.self) {
                Task { await self?.remoteChanged(notice.remote) }
                return
            }
            guard env.stream == LinkStream.vault, let payload = env.payload,
                  let event = VaultEvent.decode(payload) else { return }
            self?.eventBox.yield(event)
        })
        let timeout = attemptTimeout
        let becameReady = await ready.wait(timeout: timeout)
        guard becameReady else {
            peer.close()
            return false
        }
        let hello = LinkHello(deviceID: config.deviceID, deviceName: config.deviceName,
                              proof: LinkSecret.helloProof(secret: config.secret, deviceID: config.deviceID))
        do {
            let security = try await peer.secure(deviceID: config.deviceID, secret: config.secret)
            let result = try await peer.call(LinkStream.meta, LinkVerb.hello, try LinkJSON.encode(hello),
                                             as: LinkHelloResult.self, timeout: 10)
            self.peer = peer
            isOnline = true
            attempt = 0
            if result.macName != config.macName { self.config?.macName = result.macName }
            await remoteChanged(result.remote)
            await statusModel.update(.online(macName: result.macName), security: security, overTailnet: overTailnet)
            onlineBox.yield(())
            return true
        } catch {
            peer.close()
            await statusModel.update(.error((error as? LinkError)?.message ?? error.localizedDescription))
            return false
        }
    }

    /// The Mac's tailnet address appeared, changed or went: keep it for the
    /// next connection and have the app save it. A Mac from before Away from
    /// home sends none, the same as one with it off.
    private func remoteChanged(_ remote: LinkRemoteEndpoint?) async {
        guard var config, config.remote != remote else { return }
        config.remote = remote
        self.config = config
        await statusModel.setRemoteOffered(remote != nil)
        configBox.yield(config)
    }

    private func peerClosed(_ closed: LinkPeer) async {
        guard closed === peer else { return }
        peer = nil
        isOnline = false
        guard wanted else { return }
        await statusModel.update(.offline)
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard wanted else { return }
        reconnectTask?.cancel()
        let delay = backoff.delay(attempt: attempt)
        attempt += 1
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.retryIfIdle()
        }
    }

    private func retryIfIdle() {
        guard wanted, !isOnline, connectTask == nil else { return }
        startAttempt()
    }

    // MARK: - Requests

    public func request(_ stream: String, _ type: String, _ payload: LinkJSON? = nil,
                        timeout: TimeInterval = 30) async throws -> LinkJSON {
        guard let peer, isOnline else { throw LinkError.notConnected }
        return try await peer.request(stream, type, payload, timeout: timeout)
    }

    private func call<Reply: Decodable>(_ stream: String, _ type: String, _ payload: LinkJSON? = nil,
                                        as: Reply.Type) async throws -> Reply {
        guard let peer, isOnline else { throw LinkError.notConnected }
        return try await peer.call(stream, type, payload, as: Reply.self)
    }

    // MARK: - VaultSyncChannel

    public func vaultList(sinceRev: Int64?) async throws -> VaultListResult {
        try await call(LinkStream.vault, "list", try LinkJSON.encode(VaultListRequest(sinceRev: sinceRev)),
                       as: VaultListResult.self)
    }

    public func vaultUpsert(_ entry: EncryptedVaultEntry) async throws -> VaultRevResult {
        try await call(LinkStream.vault, "upsert", try LinkJSON.encode(entry), as: VaultRevResult.self)
    }

    public func vaultDelete(id: String) async throws -> VaultRevResult {
        try await call(LinkStream.vault, "delete", try LinkJSON.encode(VaultDeleteRequest(id: id)),
                       as: VaultRevResult.self)
    }

    public func getSalt() async throws -> VaultSaltResult {
        try await call(LinkStream.vault, "get_salt", as: VaultSaltResult.self)
    }

    public func setSalt(_ salt: String, baseRev: Int64?, keyring: VaultKeyringInfo?) async throws -> VaultRevResult {
        try await call(LinkStream.vault, "set_salt",
                       try LinkJSON.encode(VaultSetSaltRequest(salt: salt, baseRev: baseRev, keyring: keyring)),
                       as: VaultRevResult.self)
    }

    public func attachmentList(sinceRev: Int64?) async throws -> VaultAttachmentListResult {
        try await call(LinkStream.vault, "attachment_list", try LinkJSON.encode(VaultListRequest(sinceRev: sinceRev)),
                       as: VaultAttachmentListResult.self)
    }

    public func attachmentPut(_ chunk: VaultAttachmentPutRequest) async throws -> VaultAttachmentPutResult {
        try await call(LinkStream.vault, "attachment_put", try LinkJSON.encode(chunk), as: VaultAttachmentPutResult.self)
    }

    public func attachmentGet(id: String, index: Int) async throws -> VaultAttachmentChunk {
        try await call(LinkStream.vault, "attachment_get",
                       try LinkJSON.encode(VaultAttachmentGetRequest(id: id, index: index)), as: VaultAttachmentChunk.self)
    }

    public func attachmentDelete(id: String) async throws -> VaultRevResult {
        try await call(LinkStream.vault, "attachment_delete", try LinkJSON.encode(VaultDeleteRequest(id: id)),
                       as: VaultRevResult.self)
    }
}

/// Whether the phone is on Wi-Fi or wired, from `NWPathMonitor`; true until
/// the first reading.
final class LinkLocalNetworkFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true

    func set(_ new: Bool) {
        lock.lock()
        value = new
        lock.unlock()
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// One-shot "did the connection become ready" signal with a timeout.
final class LinkReadyLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Bool?
    private var continuation: CheckedContinuation<Bool, Never>?

    func finish(_ value: Bool) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = value
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }

    func wait(timeout: TimeInterval) async -> Bool {
        let timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            self?.finish(false)
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { cont in
            lock.lock()
            if let result {
                lock.unlock()
                cont.resume(returning: result)
                return
            }
            continuation = cont
            lock.unlock()
        }
    }
}

/// Where the phone keeps its pairing: the secret in the Keychain (this
/// device only), the rest in UserDefaults.
public enum LinkPairingStorage {
    static let keychainService = "com.orchestrator.link"
    static let keychainAccount = "pairing-secret"
    static let defaultsKey = "OrchestratorLinkPairedMac"

    private struct Stored: Codable {
        var macID: String
        var macName: String
        var deviceID: String
        var port: UInt16?
        var hosts: [String]
        /// Additive: absent in a pairing stored before Away from home.
        var remote: LinkRemoteEndpoint?
    }

    public static func load(deviceName: String) -> LinkClient.Config? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              let secret = loadSecret() else { return nil }
        return LinkClient.Config(macID: stored.macID, macName: stored.macName, deviceID: stored.deviceID,
                                 deviceName: deviceName, secret: secret, port: stored.port, hosts: stored.hosts,
                                 remote: stored.remote)
    }

    @discardableResult
    public static func save(_ config: LinkClient.Config) -> Bool {
        guard saveSecret(config.secret) else { return false }
        let stored = Stored(macID: config.macID, macName: config.macName, deviceID: config.deviceID,
                            port: config.port, hosts: config.hosts, remote: config.remote)
        UserDefaults.standard.set(try? JSONEncoder().encode(stored), forKey: defaultsKey)
        return true
    }

    public static func forget() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        SecItemDelete(baseQuery as CFDictionary)
    }

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: keychainService,
         kSecAttrAccount as String: keychainAccount]
    }

    private static func saveSecret(_ secret: Data) -> Bool {
        SecItemDelete(baseQuery as CFDictionary)
        var add = baseQuery
        add[kSecValueData as String] = secret
        // AfterFirstUnlock: background refresh must read it with the screen locked.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    private static func loadSecret() -> Data? {
        var query = baseQuery
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }
}
