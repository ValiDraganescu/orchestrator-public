import Foundation

/// Lock-protected map from request id → continuation, for one `LinkPeer`.
/// The connection's receive path resolves entries off any isolation domain;
/// each continuation is resumed exactly once (`resolve` or `fail`) and a
/// late second resolution is dropped instead of trapping.
final class LinkPendingRequests: @unchecked Sendable {
    typealias Continuation = CheckedContinuation<LinkEnvelope, Error>

    private let lock = NSLock()
    private var map: [String: Continuation] = [:]

    func register(_ id: String, _ continuation: Continuation) {
        lock.lock(); defer { lock.unlock() }
        map[id] = continuation
    }

    @discardableResult
    func take(_ id: String) -> Continuation? {
        lock.lock(); defer { lock.unlock() }
        return map.removeValue(forKey: id)
    }

    func resolve(_ id: String, with envelope: LinkEnvelope) {
        take(id)?.resume(returning: envelope)
    }

    func fail(_ id: String, with error: Error) {
        take(id)?.resume(throwing: error)
    }

    /// Fail every waiting request (the connection closed).
    func failAll(with error: Error) {
        lock.lock()
        let drained = map
        map.removeAll()
        lock.unlock()
        for cont in drained.values { cont.resume(throwing: error) }
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return map.count
    }
}
