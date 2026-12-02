import Foundation

/// JSON-RPC 2.0 over a language server's stdin / stdout with LSP's
/// `Content-Length` framing. Every message is written in the order it was
/// sent, on one serial queue: a completion request asked for right after a
/// `didChange` always reaches the server after it (a request goes on the
/// queue before the caller suspends). Server requests are always answered,
/// with null when nobody handles them, so a server never waits on us.
final class RPCConnection: @unchecked Sendable {
    struct RemoteError: Error, CustomStringConvertible {
        let code: Int
        let message: String
        var description: String { "\(message) (\(code))" }
    }

    struct Closed: Error, CustomStringConvertible {
        var description: String { "the language server is not running" }
    }

    typealias Reply = @Sendable (Result<JSON, RemoteError>) -> Void

    private let process = Process()
    private let stdin = Pipe()
    private let stdout = Pipe()
    private let writes = DispatchQueue(label: "codeintel.rpc.write")
    private let lock = NSLock()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var buffer = Data()
    private var closed = false

    /// Called on a background queue.
    var onNotification: (@Sendable (String, JSON?) -> Void)?
    /// Called on a background queue; must call `reply` once.
    var onRequest: (@Sendable (String, JSON?, @escaping Reply) -> Void)?

    var processIdentifier: Int32 { process.processIdentifier }

    init(executable: String, arguments: [String], environment: [String: String], cwd: String,
         log: String, onExit: @escaping @Sendable (Int32) -> Void) throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: (log as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: log) { fm.createFile(atPath: log, contents: nil) }
        let logHandle = FileHandle(forWritingAtPath: log)
        _ = try? logHandle?.seekToEnd()
        let stamp = ISO8601DateFormatter().string(from: Date())
        try? logHandle?.write(contentsOf: Data("\n[\(stamp)] $ \(([executable] + arguments).joined(separator: " "))\n".utf8))

        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = logHandle ?? FileHandle.nullDevice
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                self?.receive(data)
            }
        }
        process.terminationHandler = { [weak self] process in
            try? logHandle?.close()
            self?.close()
            onExit(process.terminationStatus)
        }
        try process.run()
    }

    // MARK: Sending

    func notify(_ method: String, _ params: JSON? = nil) {
        var message: [String: JSON] = ["jsonrpc": "2.0", "method": .string(method)]
        if let params { message["params"] = params }
        write(.object(message))
    }

    func request(_ method: String, _ params: JSON? = nil) async throws -> JSON {
        let id: Int = lock.withLock {
            defer { nextID += 1 }
            return nextID
        }
        var message: [String: JSON] = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method)]
        if let params { message["params"] = params }
        let encoded = JSON.object(message)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSON, Error>) in
                let isClosed: Bool = lock.withLock {
                    if closed { return true }
                    pending[id] = continuation
                    return false
                }
                if isClosed { return continuation.resume(throwing: Closed()) }
                // Queued before this call suspends: ordered after every
                // message sent before it.
                write(encoded)
            }
        } onCancel: {
            let continuation = self.lock.withLock { self.pending.removeValue(forKey: id) }
            guard let continuation else { return }
            self.notify("$/cancelRequest", ["id": .number(Double(id))])
            continuation.resume(throwing: CancellationError())
        }
    }

    private func write(_ message: JSON) {
        guard let body = try? JSONEncoder().encode(message) else { return }
        var data = Data("Content-Length: \(body.count)\r\n\r\n".utf8)
        data.append(body)
        let handle = stdin.fileHandleForWriting
        let process = self.process
        writes.async {
            guard process.isRunning else { return }
            try? handle.write(contentsOf: data)
        }
    }

    // MARK: Receiving

    private func receive(_ data: Data) {
        var messages: [JSON] = []
        lock.withLock {
            buffer.append(data)
            while let message = nextMessage() { messages.append(message) }
        }
        for message in messages { dispatch(message) }
    }

    /// One framed message off the front of `buffer` (lock held).
    private func nextMessage() -> JSON? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = buffer.range(of: separator) else { return nil }
        let header = String(decoding: buffer[buffer.startIndex..<headerEnd.lowerBound], as: UTF8.self)
        var length: Int?
        for line in header.split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                length = Int(parts[1].trimmingCharacters(in: .whitespaces))
            }
        }
        guard let length else {
            // Not a header: drop it and resynchronise.
            buffer.removeSubrange(buffer.startIndex..<headerEnd.upperBound)
            return nil
        }
        let bodyStart = headerEnd.upperBound
        guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= length else { return nil }
        let bodyEnd = buffer.index(bodyStart, offsetBy: length)
        let body = buffer[bodyStart..<bodyEnd]
        buffer.removeSubrange(buffer.startIndex..<bodyEnd)
        buffer = Data(buffer)
        return (try? JSONDecoder().decode(JSON.self, from: Data(body))) ?? .null
    }

    private func dispatch(_ message: JSON) {
        let method = message["method"]?.string
        let idValue = message["id"]
        if let method {
            if let idValue, !idValue.isNull {
                let handler = onRequest
                let reply: Reply = { [weak self] result in
                    var response: [String: JSON] = ["jsonrpc": "2.0", "id": idValue]
                    switch result {
                    case .success(let value): response["result"] = value
                    case .failure(let error): response["error"] = ["code": .number(Double(error.code)), "message": .string(error.message)]
                    }
                    self?.write(.object(response))
                }
                if let handler { handler(method, message["params"], reply) } else { reply(.success(.null)) }
            } else {
                onNotification?(method, message["params"])
            }
            return
        }
        guard let id = idValue?.int else { return }
        let continuation = lock.withLock { pending.removeValue(forKey: id) }
        if let error = message["error"] {
            continuation?.resume(throwing: RemoteError(code: error["code"]?.int ?? 0, message: error["message"]?.string ?? "error"))
        } else {
            continuation?.resume(returning: message["result"] ?? .null)
        }
    }

    // MARK: Lifecycle

    private func close() {
        let waiting: [CheckedContinuation<JSON, Error>] = lock.withLock {
            closed = true
            defer { pending.removeAll() }
            return Array(pending.values)
        }
        for continuation in waiting { continuation.resume(throwing: Closed()) }
    }

    func terminate() {
        stdout.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
        close()
    }
}
