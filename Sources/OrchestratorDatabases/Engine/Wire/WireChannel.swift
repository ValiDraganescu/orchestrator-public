import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import os

/// Set once the socket is gone (the server closed it, a network error, or
/// `close()`), readable from any thread without a hop.
final class ClosedFlag: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)
    var isSet: Bool { state.withLock { $0 } }
    func set() { state.withLock { $0 = true } }
}

/// Hands every inbound chunk to an `AsyncThrowingStream`; the session reads
/// messages from it in order. The end of the stream is the end of the
/// connection.
private final class ByteStreamHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private let continuation: AsyncThrowingStream<ByteBuffer, Error>.Continuation
    private let closed: ClosedFlag

    init(continuation: AsyncThrowingStream<ByteBuffer, Error>.Continuation, closed: ClosedFlag) {
        self.continuation = continuation
        self.closed = closed
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        continuation.yield(unwrapInboundIn(data))
    }

    func channelInactive(context: ChannelHandlerContext) {
        closed.set()
        continuation.finish()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        closed.set()
        continuation.finish(throwing: error)
        context.close(promise: nil)
    }
}

/// One TCP connection to a Postgres server: writes frontend messages, reads
/// backend messages. Not thread-safe: its owner (`PostgresSession`, or the
/// connect sequence before it) uses it from one task at a time.
final class WireChannel: @unchecked Sendable {
    let channel: Channel
    let closed: ClosedFlag
    private var iterator: AsyncThrowingStream<ByteBuffer, Error>.AsyncIterator
    private var buffer = ByteBufferAllocator().buffer(capacity: 16 * 1024)

    private init(channel: Channel, stream: AsyncThrowingStream<ByteBuffer, Error>, closed: ClosedFlag) {
        self.channel = channel
        self.closed = closed
        self.iterator = stream.makeAsyncIterator()
    }

    static func connect(host: String, port: Int, timeout: TimeAmount = .seconds(10)) async throws -> WireChannel {
        let (stream, continuation) = AsyncThrowingStream<ByteBuffer, Error>.makeStream()
        let closed = ClosedFlag()
        let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(timeout)
            .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
            .channelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(ByteStreamHandler(continuation: continuation, closed: closed))
                }
            }
        do {
            let channel = try await bootstrap.connect(host: host, port: port).get()
            return WireChannel(channel: channel, stream: stream, closed: closed)
        } catch {
            continuation.finish()
            throw DatabaseClientError("Could not connect to \(host):\(port): \(Self.describe(error))")
        }
    }

    // MARK: - Writing

    func send(_ message: ByteBuffer) async throws {
        do {
            try await channel.writeAndFlush(message).get()
        } catch {
            closed.set()
            // The reason the channel closed (a refused TLS handshake, …) is
            // waiting in the stream: it says more than "closed channel".
            try await fill()
            throw DatabaseClientError("Lost the connection to the server: \(Self.describe(error))")
        }
    }

    func close() {
        closed.set()
        channel.close(promise: nil)
    }

    // MARK: - Reading

    /// The next backend message. Throws `DatabaseClientError` when the
    /// connection ended.
    func next() async throws -> BackendMessage {
        while true {
            do {
                if let message = try BackendMessage.parse(from: &buffer) {
                    if buffer.readerIndex > 64 * 1024 { buffer.discardReadBytes() }
                    return message
                }
            } catch let error as BackendMessage.ProtocolError {
                close()
                throw DatabaseClientError("Unexpected data from the server (\(error.description)).")
            }
            try await fill()
        }
    }

    /// One unframed byte (the answer to SSLRequest).
    func readByte() async throws -> UInt8 {
        while buffer.readableBytes == 0 { try await fill() }
        return buffer.readInteger()!
    }

    var hasBufferedBytes: Bool { buffer.readableBytes > 0 }

    private func fill() async throws {
        let chunk: ByteBuffer?
        do {
            chunk = try await iterator.next()
        } catch {
            closed.set()
            if error is NIOSSLError || error is BoringSSLError {
                throw DatabaseClientError("The TLS handshake failed: \(error)")
            }
            throw DatabaseClientError("Lost the connection to the server: \(Self.describe(error))")
        }
        guard var chunk else {
            closed.set()
            throw DatabaseClientError("The server closed the connection.")
        }
        buffer.writeBuffer(&chunk)
    }

    // MARK: - TLS

    /// Puts TLS under the protocol after the server said `S` to SSLRequest.
    func startTLS(mode: SSLMode, serverHostname: String) async throws {
        var config = TLSConfiguration.makeClientConfiguration()
        switch mode {
        case .disable, .prefer, .require: config.certificateVerification = .none
        case .verifyCA: config.certificateVerification = .noHostnameVerification
        case .verifyFull: config.certificateVerification = .fullVerification
        }
        // SNI takes a name, never an IP literal.
        let isIP = IPv4Address(serverHostname) != nil || serverHostname.contains(":")
        let channel = self.channel
        do {
            let context = try NIOSSLContext(configuration: config)
            try await channel.eventLoop.submit {
                let handler = try NIOSSLClientHandler(context: context, serverHostname: isIP ? nil : serverHostname)
                try channel.pipeline.syncOperations.addHandler(handler, position: .first)
            }.get()
        } catch {
            close()
            throw DatabaseClientError("Could not start TLS: \(Self.describe(error))")
        }
    }

    static func describe(_ error: Error) -> String {
        if let client = error as? DatabaseClientError { return client.message }
        if let ssl = error as? NIOSSLError { return "TLS: \(ssl)" }
        if let io = error as? IOError { return io.description }
        if error is ChannelError, case ChannelError.connectTimeout = error { return "timed out" }
        return String(describing: error)
    }
}

/// Minimal dotted-quad check, so an IP is never sent as SNI.
private struct IPv4Address {
    init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }) else { return nil }
    }
}
