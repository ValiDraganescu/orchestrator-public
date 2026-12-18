import Foundation
import Network

/// One end of a link connection, symmetric on both devices: either side
/// sends requests (`request`) and events (`sendEvent`) and answers the
/// other side's requests through `onRequest`. Wraps one `NWConnection`;
/// all its callbacks run on `queue`.
///
/// Forward secrecy (`LinkKeyExchange.swift`): the phone calls `secure` before
/// its hello; the Mac installs `setKeyExchangeResponder` before `start`. Once
/// the exchange completes, every frame both ways is sealed by a
/// `LinkFrameCipher`; a frame that doesn't open closes the connection.
public final class LinkPeer: @unchecked Sendable {
    public typealias RequestHandler = @Sendable (LinkEnvelope) async throws -> LinkJSON
    public typealias EventHandler = @Sendable (LinkEnvelope) -> Void
    /// The Mac's side of `meta/kex`: the request → the reply and the cipher.
    /// Runs synchronously on the receive path, so no later frame is read
    /// before the cipher is in place.
    public typealias KeyExchangeResponder = @Sendable (LinkKexRequest) throws -> (LinkKexResult, LinkFrameCipher)

    public enum State: Sendable {
        case ready
        /// Network.framework can't reach the other side yet (e.g. the Mac's
        /// Bonjour name doesn't resolve). The connection keeps trying until
        /// cancelled.
        case waiting(String)
        case closed(String?)
    }

    public let connection: NWConnection
    private let queue: DispatchQueue
    private let pending = LinkPendingRequests()
    private let lock = NSLock()
    private var reader = LinkFrame.Reader()
    private var onState: (@Sendable (State) -> Void)?
    private var onRequest: RequestHandler?
    private var onEvent: EventHandler?
    private var isClosed = false
    private var cipher: LinkFrameCipher?
    private var keyExchangeResponder: KeyExchangeResponder?
    /// The device id `meta/kex` ran for (Mac side).
    private var kexDeviceID: String?
    /// Run synchronously when the reply to that request id arrives, before
    /// the next frame is read (the phone's `secure`).
    private var replyHooks: [String: @Sendable (LinkEnvelope) -> Void] = [:]
    private var framesReceived = 0

    public init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    public var remoteDescription: String { "\(connection.endpoint)" }

    /// `.forwardSecret` once `meta/kex` completed, else `.legacy`.
    public var security: LinkSecurity {
        lock.lock(); defer { lock.unlock() }
        return cipher == nil ? .legacy : .forwardSecret
    }

    /// The device id the completed `meta/kex` was for (Mac side), nil before
    /// or without one.
    public var keyExchangeDeviceID: String? {
        lock.lock(); defer { lock.unlock() }
        return cipher == nil ? nil : kexDeviceID
    }

    /// Mac side: answer `meta/kex` when it is the connection's first frame.
    /// Call before `start`.
    public func setKeyExchangeResponder(_ responder: @escaping KeyExchangeResponder) {
        lock.lock()
        keyExchangeResponder = responder
        lock.unlock()
    }

    /// Phone side, right after the connection is ready and before the hello:
    /// run `meta/kex`. Returns `.forwardSecret` with the cipher installed, or
    /// `.legacy` when the Mac refused the verb (a Mac from before it: it
    /// answers "say hello first"), so the caller goes on with a plain hello
    /// on the same connection. Throws when the Mac's answer doesn't check
    /// out (never fall back then), or on timeout / disconnect.
    public func secure(deviceID: String, secret: Data, timeout: TimeInterval = 10) async throws -> LinkSecurity {
        let initiator = try LinkKex.Initiator(deviceID: deviceID, secret: secret)
        let envelope = LinkEnvelope(stream: LinkStream.meta, type: LinkVerb.kex, id: LinkEnvelope.newID(),
                                    payload: try LinkJSON.encode(initiator.request))
        let outcome = LinkKexOutcome()
        setReplyHook(envelope.id) { [weak self] reply in
            guard reply.type != "error" else { outcome.set(.refused); return }
            do {
                guard let payload = reply.payload else {
                    throw LinkError(code: "kex_invalid", message: "The Mac's key exchange answer was empty.")
                }
                let result: LinkKexResult
                do { result = try payload.decode(LinkKexResult.self) } catch {
                    throw LinkError(code: "kex_invalid", message: "The Mac's key exchange answer couldn't be read.")
                }
                let cipher = try initiator.finish(result)
                self?.install(cipher)
                outcome.set(.secured)
            } catch {
                outcome.set(.failed(error as? LinkError
                                    ?? LinkError(code: "kex_invalid", message: error.localizedDescription)))
            }
        }
        defer { setReplyHook(envelope.id, nil) }
        do {
            _ = try await send(request: envelope, timeout: timeout)
        } catch {
            // An error reply is the old Mac's refusal; anything else
            // (timeout, disconnect) is a failed attempt.
            guard outcome.value == .refused else {
                if case .failed(let failure) = outcome.value { throw failure }
                throw error
            }
        }
        switch outcome.value {
        case .secured: return .forwardSecret
        case .refused: return .legacy
        case .failed(let error): throw error
        case nil: throw LinkError(code: "kex_invalid", message: "The Mac's key exchange answer couldn't be read.")
        }
    }

    private func setReplyHook(_ id: String, _ hook: (@Sendable (LinkEnvelope) -> Void)?) {
        lock.lock()
        replyHooks[id] = hook
        lock.unlock()
    }

    private func install(_ cipher: LinkFrameCipher) {
        lock.lock()
        self.cipher = cipher
        lock.unlock()
    }

    /// Install the handlers and start the connection. Receiving begins once
    /// it is ready.
    public func start(onState: @escaping @Sendable (State) -> Void,
                      onRequest: @escaping RequestHandler,
                      onEvent: @escaping EventHandler) {
        lock.lock()
        self.onState = onState
        self.onRequest = onRequest
        self.onEvent = onEvent
        lock.unlock()
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.receive()
                self.emit(.ready)
            case .waiting(let error):
                self.emit(.waiting("\(error)"))
            case .failed(let error):
                self.finish("\(error)")
            case .cancelled:
                self.finish(nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    public func close() {
        connection.cancel()
    }

    // MARK: - Outbound

    /// Send a request and wait for its reply payload (`.null` when the reply
    /// has none). Throws the other side's `LinkError`, `.timedOut`, or
    /// `.notConnected` when the connection closes first.
    public func request(_ stream: String, _ type: String, _ payload: LinkJSON? = nil,
                        timeout: TimeInterval = 30) async throws -> LinkJSON {
        let envelope = LinkEnvelope(stream: stream, type: type, id: LinkEnvelope.newID(), payload: payload ?? .object([:]))
        return try await send(request: envelope, timeout: timeout)
    }

    private func send(request envelope: LinkEnvelope, timeout: TimeInterval) async throws -> LinkJSON {
        let id = envelope.id
        let pending = self.pending
        let reply: LinkEnvelope = try await withCheckedThrowingContinuation { cont in
            if closed {
                cont.resume(throwing: LinkError.notConnected)
                return
            }
            pending.register(id, cont)
            let timer = Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                pending.fail(id, with: LinkError.timedOut)
            }
            do {
                try sendFrame(envelope) { error in
                    if error != nil {
                        timer.cancel()
                        pending.fail(id, with: LinkError.notConnected)
                    }
                }
            } catch {
                timer.cancel()
                pending.fail(id, with: LinkError.notConnected)
            }
        }
        if reply.type == "error" {
            throw (try? reply.payload?.decode(LinkError.self))
                ?? LinkError(code: "unknown", message: "The other device refused the request.")
        }
        return reply.payload ?? .null
    }

    /// Typed convenience over `request`.
    public func call<Reply: Decodable>(_ stream: String, _ type: String, _ payload: LinkJSON? = nil,
                                       as: Reply.Type, timeout: TimeInterval = 30) async throws -> Reply {
        let raw = try await request(stream, type, payload, timeout: timeout)
        do {
            return try raw.decode(Reply.self)
        } catch {
            throw LinkError(code: "bad_reply", message: "\(stream)/\(type): the reply couldn't be read (\(error))")
        }
    }

    public func sendEvent(_ stream: String, _ payload: LinkJSON) {
        let envelope = LinkEnvelope(stream: stream, type: "event", id: LinkEnvelope.newID(), payload: payload)
        try? sendFrame(envelope)
    }

    /// Encode, seal when the session is secured, and send — under the lock,
    /// so frames leave in the order their nonces were taken.
    private func sendFrame(_ envelope: LinkEnvelope, completion: (@Sendable (NWError?) -> Void)? = nil) throws {
        let body = try JSONEncoder().encode(envelope)
        lock.lock()
        defer { lock.unlock() }
        let wire = try cipher.map { try $0.seal(body) } ?? body
        connection.send(content: LinkFrame.frame(wire), completion: .contentProcessed { completion?($0) })
    }

    /// The Mac's kex reply goes out in plaintext, then the cipher takes over
    /// both directions, in one locked step.
    private func sendThenInstall(_ reply: LinkEnvelope, cipher: LinkFrameCipher, deviceID: String) throws {
        let body = try JSONEncoder().encode(reply)
        lock.lock()
        defer { lock.unlock() }
        connection.send(content: LinkFrame.frame(body), completion: .contentProcessed { _ in })
        self.cipher = cipher
        kexDeviceID = deviceID
    }

    // MARK: - Inbound

    private var closed: Bool {
        lock.lock(); defer { lock.unlock() }
        return isClosed
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                do {
                    for body in try self.reader.append(data) {
                        guard let plain = self.open(body) else {
                            // Forged, replayed, reordered or plaintext after kex.
                            self.connection.cancel()
                            return
                        }
                        guard let envelope = try? JSONDecoder().decode(LinkEnvelope.self, from: plain) else { continue }
                        self.dispatch(envelope)
                    }
                } catch {
                    self.connection.cancel()
                    return
                }
            }
            if isComplete || error != nil {
                self.connection.cancel()
                return
            }
            self.receive()
        }
    }

    /// The body as JSON: opened by the cipher once the session is secured.
    /// Nil when it doesn't open.
    private func open(_ body: Data) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        framesReceived += 1
        guard let cipher else { return body }
        return try? cipher.open(body)
    }

    private func dispatch(_ envelope: LinkEnvelope) {
        if let replyTo = envelope.replyTo, !replyTo.isEmpty {
            lock.lock()
            let hook = replyHooks.removeValue(forKey: replyTo)
            lock.unlock()
            hook?(envelope)
            pending.resolve(replyTo, with: envelope)
            return
        }
        lock.lock()
        let onEvent = self.onEvent
        let onRequest = self.onRequest
        let responder = self.keyExchangeResponder
        let isFirstFrame = framesReceived == 1 && cipher == nil
        lock.unlock()
        if envelope.stream == LinkStream.meta, envelope.type == LinkVerb.kex, let responder {
            respondToKeyExchange(envelope, responder: responder, isFirstFrame: isFirstFrame)
            return
        }
        if envelope.type == "event" {
            onEvent?(envelope)
            return
        }
        guard let onRequest else { return }
        Task { [weak self] in
            var reply = LinkEnvelope(stream: envelope.stream, type: envelope.type + ".result",
                                     id: LinkEnvelope.newID(), replyTo: envelope.id)
            do {
                reply.payload = try await onRequest(envelope)
            } catch {
                let linkError = error as? LinkError ?? LinkError(code: "failed", message: error.localizedDescription)
                reply.type = "error"
                reply.payload = try? LinkJSON.encode(linkError)
            }
            try? self?.sendFrame(reply)
        }
    }

    /// Synchronous on the receive path: reply, then install the cipher before
    /// the next frame is read. Refusals are plaintext `error` replies.
    private func respondToKeyExchange(_ envelope: LinkEnvelope, responder: KeyExchangeResponder, isFirstFrame: Bool) {
        var reply = LinkEnvelope(stream: envelope.stream, type: envelope.type + ".result",
                                 id: LinkEnvelope.newID(), replyTo: envelope.id)
        do {
            guard isFirstFrame else {
                throw LinkError(code: "kex_late", message: "The key exchange must be the connection's first message.")
            }
            guard let request = try? envelope.payload?.decode(LinkKexRequest.self) else {
                throw LinkError(code: "kex_invalid", message: "The key exchange request couldn't be read.")
            }
            let (result, cipher) = try responder(request)
            reply.payload = try LinkJSON.encode(result)
            try sendThenInstall(reply, cipher: cipher, deviceID: request.deviceID)
        } catch {
            let linkError = error as? LinkError ?? LinkError(code: "kex_failed", message: "\(error)")
            reply.type = "error"
            reply.payload = try? LinkJSON.encode(linkError)
            try? sendFrame(reply)
        }
    }

    private func emit(_ state: State) {
        lock.lock()
        let handler = onState
        lock.unlock()
        handler?(state)
    }

    private func finish(_ reason: String?) {
        lock.lock()
        let already = isClosed
        isClosed = true
        let handler = onState
        lock.unlock()
        guard !already else { return }
        pending.failAll(with: LinkError.notConnected)
        if case .failed = connection.state { connection.cancel() }
        handler?(.closed(reason))
    }
}

/// What came back for the phone's `meta/kex`, set on the receive path.
final class LinkKexOutcome: @unchecked Sendable {
    enum Value: Equatable {
        case secured
        /// An `error` reply: the Mac predates `meta/kex` (or refused it).
        case refused
        case failed(LinkError)
    }

    private let lock = NSLock()
    private var stored: Value?

    var value: Value? {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    func set(_ value: Value) {
        lock.lock()
        stored = value
        lock.unlock()
    }
}
