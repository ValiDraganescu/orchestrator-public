import Foundation
import Network
import OrchestratorShared
import SystemConfiguration

/// The Mac's side of the link: a Bonjour-advertised TLS-PSK listener on the
/// local network that paired phones connect to, plus the vault hub store
/// they sync against. There is no server anywhere else — the phone syncs
/// only while it can reach this Mac (same Wi-Fi). See CLAUDE.md here.
///
/// - Listens only while at least one device is paired (or a pairing QR is
///   open), so an unpaired Mac exposes nothing on the network.
/// - A connection starts with `meta/kex` (forward-secret session keys,
///   `LinkKeyExchange.swift`) then `meta/hello`, whose proof is made from
///   that device's secret; everything else is refused before the hello. A
///   phone from before `meta/kex` starts with the hello and is let in on
///   TLS-PSK alone (logged, shown in Settings → iPhone).
/// - Vault verbs go to `VaultHubStore`; a change from one device becomes a
///   `vault/event` to every other connected device and, for phone changes,
///   to the Mac's own vault (`vaultChannel.vaultEvents`).
/// - `alarm/state` and `alarm/report` are answered by `ReminderStore`;
///   `pushAlarms` sends `alarm/apply` to every connected phone.
@MainActor
public final class PhoneLinkHub: ObservableObject {
    public static let shared = PhoneLinkHub()

    public enum ListenerState: Equatable {
        /// Not listening, with the reason.
        case off(String)
        case starting
        case listening(port: UInt16)
        case failed(String)
    }

    /// Persistence for paired devices; tests inject an in-memory one.
    public struct Registry: Sendable {
        public var load: @Sendable () -> [PairedDevice]
        public var save: @Sendable ([PairedDevice]) -> Void

        public init(load: @escaping @Sendable () -> [PairedDevice], save: @escaping @Sendable ([PairedDevice]) -> Void) {
            self.load = load
            self.save = save
        }

        public static let keychain = Registry(load: { PhoneLinkDevices.load() },
                                              save: { PhoneLinkDevices.save($0) })
    }

    /// A pairing QR on screen, waiting for the phone's first hello.
    public struct PendingPairing: Equatable {
        public let code: LinkPairingCode
        public let startedAt: Date
    }

    @Published public private(set) var listenerState: ListenerState = .off("Not started")
    @Published public private(set) var devices: [PairedDevice] = [] {
        didSet { kexSecrets.replace(with: devices) }
    }
    @Published public private(set) var connectedDeviceIDs: Set<String> = []
    /// How each connected device's session is protected.
    @Published public private(set) var connectionSecurity: [String: LinkSecurity] = [:]
    @Published public private(set) var pendingPairing: PendingPairing?
    /// This Mac's address on the user's tailnet, set by `PhoneLinkRemote`
    /// (OrchestratorTailnet) while Away from home is on and signed in. Every
    /// hello carries it and connected phones hear of each change, so a phone
    /// paired at home learns where to find the Mac away from it.
    @Published public private(set) var remoteEndpoint: LinkRemoteEndpoint?

    /// The port the listener is on now; the tailnet listener forwards here.
    public var listeningPort: UInt16? {
        if case .listening(let port) = listenerState { return port }
        return nil
    }

    public let vaultChannel: HubVaultChannel
    public let macID: String
    private let registry: Registry
    private let advertise: Bool
    private let fixedPort: UInt16?
    private var listener: NWListener?
    private var sessions: [ObjectIdentifier: Session] = [:]
    private let queue = DispatchQueue(label: "orchestrator.phonelink.hub")
    private var started = false
    /// The paired secrets for `meta/kex`, which runs on `queue`.
    private nonisolated let kexSecrets = LinkSecretTable()

    private static let portKey = "OrchestratorPhoneLinkPort"

    final class Session {
        let peer: LinkPeer
        var deviceID: String?
        init(peer: LinkPeer) { self.peer = peer }
    }

    private convenience init() {
        self.init(store: try? VaultHubStore(), registry: .keychain, macID: PhoneLinkDevices.macID,
                  advertise: true, port: UserDefaults.standard.object(forKey: Self.portKey) as? UInt16)
    }

    /// `port` nil = any free port (remembered for next time when advertising).
    public init(store: VaultHubStore?, registry: Registry, macID: String, advertise: Bool, port: UInt16?) {
        self.registry = registry
        self.macID = macID
        self.advertise = advertise
        self.fixedPort = port
        self.vaultChannel = HubVaultChannel(store: store)
        vaultChannel.hub = self
    }

    public var macName: String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? Host.current().localizedName ?? "Mac"
    }

    /// Load the paired devices and listen if any. Called once at launch.
    public func start() {
        guard !started else { return }
        started = true
        if AppFlavor.isLab {
            listenerState = .off("Off in Orchestrator Lab (the daily driver owns the phone link)")
            return
        }
        devices = PhoneLinkDevices.pruned(registry.load())
        registry.save(devices)
        restartListener()
    }

    // MARK: - Pairing

    /// Mint a device id + secret, start listening for it and return what the
    /// QR shows. Waits briefly for the listener so the QR carries the port.
    public func beginPairing() async -> LinkPairingCode? {
        if !started { start() }
        guard !AppFlavor.isLab else { return nil }
        cancelPairing()
        let deviceID = UUID().uuidString.lowercased()
        let secret = LinkSecret.generate()
        devices.append(PairedDevice(id: deviceID, name: "New device", secret: secret.base64EncodedString(),
                                    pairedAt: Date(), confirmedAt: nil, lastSeenAt: nil))
        registry.save(devices)
        restartListener()
        for _ in 0..<30 {
            if case .listening = listenerState { break }
            if case .failed = listenerState { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard case .listening(let port) = listenerState else { return nil }
        let code = LinkPairingCode(macID: macID, macName: macName, deviceID: deviceID, secret: secret,
                                   port: port, hosts: Self.localAddresses())
        pendingPairing = PendingPairing(code: code, startedAt: Date())
        return code
    }

    /// Close the QR. An unconfirmed device from it is dropped.
    public func cancelPairing() {
        guard let pending = pendingPairing else { return }
        pendingPairing = nil
        if devices.contains(where: { $0.id == pending.code.deviceID && !$0.isConfirmed }) {
            devices.removeAll { $0.id == pending.code.deviceID }
            registry.save(devices)
            restartListener()
        }
    }

    /// Unpair: drop its secret and close its connection.
    public func forget(_ deviceID: String) {
        devices.removeAll { $0.id == deviceID }
        registry.save(devices)
        for (key, session) in sessions where session.deviceID == deviceID {
            session.peer.close()
            sessions[key] = nil
        }
        connectedDeviceIDs.remove(deviceID)
        connectionSecurity[deviceID] = nil
        restartListener()
    }

    /// Set or clear the tailnet address (`PhoneLinkRemote`) and tell every
    /// connected phone.
    public func setRemoteEndpoint(_ endpoint: LinkRemoteEndpoint?) {
        guard endpoint != remoteEndpoint else { return }
        remoteEndpoint = endpoint
        guard let body = try? LinkJSON.encode(LinkRemoteNotice(remote: endpoint)) else { return }
        for session in sessions.values where session.deviceID != nil {
            session.peer.sendEvent(LinkStream.meta, body)
        }
    }

    // MARK: - Listener

    private func restartListener() {
        let previousPort = listener?.port
        listener?.cancel()
        listener = nil
        let keys = devices.compactMap { d in d.secretData.map { (identity: d.id, secret: $0) } }
        guard !keys.isEmpty else {
            listenerState = .off("No iPhone paired")
            return
        }
        let params = LinkTransport.parameters(keys: keys)
        params.allowLocalEndpointReuse = true
        let port = previousPort ?? fixedPort.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any
        let newListener: NWListener
        do {
            newListener = try NWListener(using: params, on: port)
        } catch {
            // The remembered port is taken: fall back to any free one.
            guard port != .any, let any = try? NWListener(using: params, on: .any) else {
                listenerState = .failed("\(error)")
                return
            }
            newListener = any
        }
        if advertise {
            let txt = NWTXTRecord(["name": macName])
            newListener.service = NWListener.Service(name: macID, type: LinkTransport.serviceType, txtRecord: txt)
        }
        newListener.stateUpdateHandler = { [weak self, weak newListener] state in
            Task { @MainActor in
                guard let self, let newListener, self.listener === newListener else { return }
                self.listenerStateChanged(state, port: newListener.port?.rawValue)
            }
        }
        newListener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        listener = newListener
        listenerState = .starting
        newListener.start(queue: queue)
    }

    private func listenerStateChanged(_ state: NWListener.State, port: UInt16?) {
        switch state {
        case .ready:
            if let port {
                listenerState = .listening(port: port)
                if advertise { UserDefaults.standard.set(port, forKey: Self.portKey) }
            }
        case .failed(let error):
            listenerState = .failed("\(error)")
            Log.info("PhoneLinkHub: listener failed — \(error)")
        case .waiting(let error):
            listenerState = .failed("Waiting for the network: \(error)")
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        let peer = LinkPeer(connection: connection, queue: queue)
        let session = Session(peer: peer)
        let key = ObjectIdentifier(session)
        sessions[key] = session
        let secrets = kexSecrets
        peer.setKeyExchangeResponder { request in
            guard let secret = secrets.secret(for: request.deviceID) else {
                throw LinkError(code: "unauthenticated", message: "This device isn't paired with this Mac.")
            }
            return try LinkKex.respond(to: request, secret: secret)
        }
        peer.start(onState: { [weak self] state in
            guard case .closed = state else { return }
            Task { @MainActor in self?.sessionClosed(key) }
        }, onRequest: { [weak self] envelope in
            guard let self else { throw LinkError.notConnected }
            return try await self.handle(envelope, session: key)
        }, onEvent: { _ in })
    }

    private func sessionClosed(_ key: ObjectIdentifier) {
        guard let session = sessions.removeValue(forKey: key) else { return }
        if let id = session.deviceID, !sessions.values.contains(where: { $0.deviceID == id }) {
            connectedDeviceIDs.remove(id)
            connectionSecurity[id] = nil
        }
    }

    // MARK: - Requests

    private func handle(_ envelope: LinkEnvelope, session key: ObjectIdentifier) async throws -> LinkJSON {
        guard let session = sessions[key] else { throw LinkError.notConnected }
        if envelope.stream == LinkStream.meta, envelope.type == LinkVerb.hello {
            return try hello(envelope.payload, session: session)
        }
        guard let deviceID = session.deviceID else {
            throw LinkError(code: "unauthenticated", message: "Say hello first.")
        }
        switch envelope.stream {
        case LinkStream.vault:
            return try await vault(envelope, from: deviceID)
        case LinkStream.alarm:
            switch envelope.type {
            case AlarmVerb.state: return ReminderStore.shared.stateReply()
            case AlarmVerb.report: return ReminderStore.shared.handleReport(envelope.payload)
            default: break
            }
        default:
            break
        }
        throw LinkError(code: "unknown_verb", message: "\(envelope.stream)/\(envelope.type)")
    }

    private func hello(_ payload: LinkJSON?, session: Session) throws -> LinkJSON {
        guard let hello = try? payload?.decode(LinkHello.self),
              let index = devices.firstIndex(where: { $0.id == hello.deviceID }),
              let secret = devices[index].secretData,
              LinkSecret.helloProof(secret: secret, deviceID: hello.deviceID) == hello.proof else {
            throw LinkError(code: "unauthenticated", message: "This device isn't paired with this Mac.")
        }
        guard session.deviceID == nil else {
            throw LinkError(code: "already_hello", message: "This connection already said hello.")
        }
        // A secured session's hello must come from the device the key
        // exchange was for.
        let kexDevice = session.peer.keyExchangeDeviceID
        if let kexDevice, kexDevice != hello.deviceID {
            throw LinkError(code: "unauthenticated", message: "The hello doesn't match the key exchange.")
        }
        let security = session.peer.security
        if security == .legacy {
            Log.info("PhoneLinkHub: \(hello.deviceName) connected without forward secrecy (its Orchestrator predates meta/kex; TLS-PSK only)")
        }
        let now = Date()
        if devices[index].confirmedAt == nil { devices[index].confirmedAt = now }
        devices[index].name = hello.deviceName
        devices[index].lastSeenAt = now
        registry.save(devices)
        session.deviceID = hello.deviceID
        connectedDeviceIDs.insert(hello.deviceID)
        connectionSecurity[hello.deviceID] = security
        if pendingPairing?.code.deviceID == hello.deviceID { pendingPairing = nil }
        return try LinkJSON.encode(LinkHelloResult(macID: macID, macName: macName, remote: remoteEndpoint))
    }

    private func vault(_ envelope: LinkEnvelope, from deviceID: String) async throws -> LinkJSON {
        let channel = vaultChannel
        let payload = envelope.payload ?? .object([:])
        switch envelope.type {
        case "list":
            let request = try? payload.decode(VaultListRequest.self)
            return try LinkJSON.encode(try await channel.vaultList(sinceRev: request?.sinceRev))
        case "get_salt":
            return try LinkJSON.encode(try await channel.getSalt())
        case "upsert":
            let entry = try decode(payload, EncryptedVaultEntry.self)
            let result = try await channel.store().upsert(entry)
            changed(.entryUpdated(id: entry.id, rev: result.rev), by: deviceID)
            return try LinkJSON.encode(result)
        case "delete":
            let request = try decode(payload, VaultDeleteRequest.self)
            let result = try await channel.store().delete(id: request.id)
            changed(.entryDeleted(id: request.id, rev: result.rev), by: deviceID)
            return try LinkJSON.encode(result)
        case "attachment_list":
            let request = try? payload.decode(VaultListRequest.self)
            return try LinkJSON.encode(try await channel.store().attachmentList(sinceRev: request?.sinceRev))
        case "attachment_put":
            let request = try decode(payload, VaultAttachmentPutRequest.self)
            let result = try await channel.store().attachmentPut(request)
            if result.complete, request.index == request.meta.chunkCount - 1 {
                changed(.attachmentUpdated(id: request.meta.id, rev: result.rev), by: deviceID)
            }
            return try LinkJSON.encode(result)
        case "attachment_get":
            let request = try decode(payload, VaultAttachmentGetRequest.self)
            return try LinkJSON.encode(try await channel.store().attachmentGet(id: request.id, index: request.index))
        case "attachment_delete":
            let request = try decode(payload, VaultDeleteRequest.self)
            let result = try await channel.store().attachmentDelete(id: request.id)
            changed(.attachmentDeleted(id: request.id, rev: result.rev), by: deviceID)
            return try LinkJSON.encode(result)
        case "set_salt":
            let request = try decode(payload, VaultSetSaltRequest.self)
            let result = try await channel.store().setSalt(request.salt, baseRev: request.baseRev, keyring: request.keyring)
            changed(.saltUpdated(rev: result.rev), by: deviceID)
            return try LinkJSON.encode(result)
        default:
            throw LinkError(code: "unknown_verb", message: "vault/\(envelope.type)")
        }
    }

    private func decode<T: Decodable>(_ payload: LinkJSON, _ type: T.Type) throws -> T {
        do { return try payload.decode(type) } catch {
            throw LinkError(code: "invalid", message: "\(T.self): \(error)")
        }
    }

    /// A device (nil = this Mac) changed the vault: tell everyone else.
    func changed(_ event: VaultEvent, by deviceID: String?) {
        for session in sessions.values where session.deviceID != nil && session.deviceID != deviceID {
            session.peer.sendEvent(LinkStream.vault, event.payload)
        }
        if deviceID != nil { vaultChannel.eventBox.yield(event) }
    }

    // MARK: - Alarms

    /// Send the desired alarms to every connected phone. Empty when none is
    /// connected; a phone that fails to answer is left out.
    public func pushAlarms(_ state: AlarmStatePayload) async -> [AlarmApplyResult] {
        let peers = sessions.values.filter { $0.deviceID != nil }.map(\.peer)
        guard !peers.isEmpty, let body = try? LinkJSON.encode(state) else { return [] }
        var results: [AlarmApplyResult] = []
        for peer in peers {
            if let result = try? await peer.call(LinkStream.alarm, AlarmVerb.apply, body,
                                                 as: AlarmApplyResult.self, timeout: 20) {
                results.append(result)
            }
        }
        return results
    }

    public var hasConnectedPhone: Bool { !connectedDeviceIDs.isEmpty }

    // MARK: - Addresses for the QR

    /// This Mac's IPv4 addresses on active non-loopback interfaces — the
    /// phone's fallback when Bonjour can't resolve the Mac.
    nonisolated static func localAddresses() -> [String] {
        var out: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if !ip.hasPrefix("169.254."), !out.contains(ip) { out.append(ip) }
        }
        return out
    }
}

/// The Mac's own vault syncing through the hub store in-process — the same
/// `VaultSyncChannel` the phone uses over the network, so
/// `PasswordManagerViewModel` runs one sync path on both devices. Changes it
/// makes are announced to connected phones; `vaultEvents` carries the
/// phones' changes.
public final class HubVaultChannel: VaultSyncChannel, @unchecked Sendable {
    private let hubStore: VaultHubStore?
    let eventBox = LinkEventStream<VaultEvent>()
    weak var hub: PhoneLinkHub?
    /// Whether the Mac has a vault on disk (set by the app; Core can't see
    /// the password manager). Lets `getSalt` tell a phone to wait for the
    /// Mac's seeding instead of creating a second vault.
    public var macHasVault: @Sendable () -> Bool = { false }

    init(store: VaultHubStore?) {
        self.hubStore = store
    }

    public var vaultEvents: AsyncStream<VaultEvent> { eventBox.stream }
    public var seedsEmptyHub: Bool { true }

    func store() throws -> VaultHubStore {
        guard let hubStore else {
            throw LinkError(code: "unavailable", message: "The phone link's store couldn't be opened.")
        }
        return hubStore
    }

    public func vaultList(sinceRev: Int64?) async throws -> VaultListResult {
        try await store().list(sinceRev: sinceRev)
    }

    public func vaultUpsert(_ entry: EncryptedVaultEntry) async throws -> VaultRevResult {
        let result = try await store().upsert(entry)
        await announce(.entryUpdated(id: entry.id, rev: result.rev))
        return result
    }

    public func vaultDelete(id: String) async throws -> VaultRevResult {
        let result = try await store().delete(id: id)
        await announce(.entryDeleted(id: id, rev: result.rev))
        return result
    }

    public func getSalt() async throws -> VaultSaltResult {
        var result = try await store().salt()
        if result.salt.isEmpty, macHasVault() { result.macVaultPending = true }
        return result
    }

    public func setSalt(_ salt: String, baseRev: Int64?, keyring: VaultKeyringInfo?) async throws -> VaultRevResult {
        let result = try await store().setSalt(salt, baseRev: baseRev, keyring: keyring)
        await announce(.saltUpdated(rev: result.rev))
        return result
    }

    public func attachmentList(sinceRev: Int64?) async throws -> VaultAttachmentListResult {
        try await store().attachmentList(sinceRev: sinceRev)
    }

    public func attachmentPut(_ chunk: VaultAttachmentPutRequest) async throws -> VaultAttachmentPutResult {
        let result = try await store().attachmentPut(chunk)
        if result.complete, chunk.index == chunk.meta.chunkCount - 1 {
            await announce(.attachmentUpdated(id: chunk.meta.id, rev: result.rev))
        }
        return result
    }

    public func attachmentGet(id: String, index: Int) async throws -> VaultAttachmentChunk {
        try await store().attachmentGet(id: id, index: index)
    }

    public func attachmentDelete(id: String) async throws -> VaultRevResult {
        let result = try await store().attachmentDelete(id: id)
        await announce(.attachmentDeleted(id: id, rev: result.rev))
        return result
    }

    private func announce(_ event: VaultEvent) async {
        await MainActor.run { hub?.changed(event, by: nil) }
    }
}

/// Device id → pairing secret, readable off the main actor (the hub's
/// `meta/kex` responder runs on the listener queue). Mirrors `devices`.
final class LinkSecretTable: @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: Data] = [:]

    func replace(with devices: [PairedDevice]) {
        var next: [String: Data] = [:]
        for device in devices {
            if let secret = device.secretData { next[device.id] = secret }
        }
        lock.lock()
        secrets = next
        lock.unlock()
    }

    func secret(for deviceID: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return secrets[deviceID]
    }
}
