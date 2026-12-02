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
    nonisolated init() {}

    func update(_ status: LinkStatus) {
        if self.status != status { self.status = status }
    }
}

/// The phone's side of the link: connects to the paired Mac (Bonjour name
/// first, then the addresses from the pairing QR), says hello, and keeps
/// reconnecting with backoff while `connect` is in effect. Only works while
/// both are on the same network — there is no server in between.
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
        /// Off in tests (no Bonjour on loopback).
        public var useBonjour: Bool

        public init(macID: String, macName: String, deviceID: String, deviceName: String, secret: Data,
                    port: UInt16?, hosts: [String], useBonjour: Bool = true) {
            self.macID = macID
            self.macName = macName
            self.deviceID = deviceID
            self.deviceName = deviceName
            self.secret = secret
            self.port = port
            self.hosts = hosts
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

    private nonisolated let eventBox = LinkEventStream<VaultEvent>()
    private nonisolated let onlineBox = LinkEventStream<Void>()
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
    }

    public func setRequestHandler(_ handler: @escaping LinkPeer.RequestHandler) {
        requestHandler = handler
    }

    public var connected: Bool { isOnline }

    // MARK: - Connect

    public func connect(_ config: Config) {
        self.config = config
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
        for endpoint in Self.endpoints(for: config) {
            if Task.isCancelled || !wanted { return }
            if await tryConnect(endpoint, config: config) { return }
        }
        await statusModel.update(.offline)
        scheduleReconnect()
    }

    static func endpoints(for config: Config) -> [NWEndpoint] {
        var out: [NWEndpoint] = []
        if config.useBonjour {
            out.append(.service(name: config.macID, type: LinkTransport.serviceType, domain: "local.", interface: nil))
        }
        if let port = config.port, let nwPort = NWEndpoint.Port(rawValue: port) {
            out += config.hosts.map { .hostPort(host: NWEndpoint.Host($0), port: nwPort) }
        }
        return out
    }

    /// One endpoint: TLS up within `attemptTimeout`, then hello.
    private func tryConnect(_ endpoint: NWEndpoint, config: Config) async -> Bool {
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
            let result = try await peer.call(LinkStream.meta, "hello", try LinkJSON.encode(hello),
                                             as: LinkHelloResult.self, timeout: 10)
            self.peer = peer
            isOnline = true
            attempt = 0
            if result.macName != config.macName { self.config?.macName = result.macName }
            await statusModel.update(.online(macName: result.macName))
            onlineBox.yield(())
            return true
        } catch {
            peer.close()
            await statusModel.update(.error((error as? LinkError)?.message ?? error.localizedDescription))
            return false
        }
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

    public func setSalt(_ salt: String, baseRev: Int64?) async throws -> VaultRevResult {
        try await call(LinkStream.vault, "set_salt",
                       try LinkJSON.encode(VaultSetSaltRequest(salt: salt, baseRev: baseRev)), as: VaultRevResult.self)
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
    }

    public static func load(deviceName: String) -> LinkClient.Config? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              let secret = loadSecret() else { return nil }
        return LinkClient.Config(macID: stored.macID, macName: stored.macName, deviceID: stored.deviceID,
                                 deviceName: deviceName, secret: secret, port: stored.port, hosts: stored.hosts)
    }

    @discardableResult
    public static func save(_ config: LinkClient.Config) -> Bool {
        guard saveSecret(config.secret) else { return false }
        let stored = Stored(macID: config.macID, macName: config.macName, deviceID: config.deviceID,
                            port: config.port, hosts: config.hosts)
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
