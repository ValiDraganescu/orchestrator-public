import Foundation
import Network

/// One end of a link connection, symmetric on both devices: either side
/// sends requests (`request`) and events (`sendEvent`) and answers the
/// other side's requests through `onRequest`. Wraps one `NWConnection`;
/// all its callbacks run on `queue`.
public final class LinkPeer: @unchecked Sendable {
    public typealias RequestHandler = @Sendable (LinkEnvelope) async throws -> LinkJSON
    public typealias EventHandler = @Sendable (LinkEnvelope) -> Void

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

    public init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    public var remoteDescription: String { "\(connection.endpoint)" }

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
        let frame = try LinkFrame.encode(envelope)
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
            connection.send(content: frame, completion: .contentProcessed { error in
                if error != nil {
                    timer.cancel()
                    pending.fail(id, with: LinkError.notConnected)
                }
            })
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
        guard let frame = try? LinkFrame.encode(envelope) else { return }
        connection.send(content: frame, completion: .contentProcessed { _ in })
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
                        guard let envelope = try? JSONDecoder().decode(LinkEnvelope.self, from: body) else { continue }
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

    private func dispatch(_ envelope: LinkEnvelope) {
        if let replyTo = envelope.replyTo, !replyTo.isEmpty {
            pending.resolve(replyTo, with: envelope)
            return
        }
        lock.lock()
        let onEvent = self.onEvent
        let onRequest = self.onRequest
        lock.unlock()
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
            guard let self, let frame = try? LinkFrame.encode(reply) else { return }
            self.connection.send(content: frame, completion: .contentProcessed { _ in })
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
