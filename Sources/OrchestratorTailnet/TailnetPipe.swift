import Foundation

/// Plain sockets around the tailnet node: connections from libtailscale are
/// socketpair ends, and the phone link's transport (Network.framework, TLS-PSK)
/// only speaks to real TCP endpoints. So the Mac forwards each tailnet
/// connection to its own listener on loopback, and the phone gives its
/// `NWConnection` a one-shot loopback listener whose one connection is
/// forwarded to a tailnet dial. The bytes stay the link's TLS throughout:
/// these pipes never see plaintext. Shared with the iPhone app by file path.
public enum TailnetPipe {
    /// Copy bytes both ways between `a` and `b` on two threads until either
    /// side ends, then close both. Returns at once.
    public static func splice(_ a: Int32, _ b: Int32, label: String) {
        noSigPipe(a)
        noSigPipe(b)
        let pair = SplicePair(a: a, b: b)
        for (from, to, name) in [(a, b, "\(label) ⇢"), (b, a, "\(label) ⇠")] {
            let thread = Thread {
                copy(from: from, to: to)
                pair.finish()
            }
            thread.name = name
            thread.start()
        }
    }

    /// A blocking TCP connect to 127.0.0.1:`port`; nil when nothing listens.
    public static func connectLoopback(port: UInt16) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = loopbackAddress(port: port)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else { Darwin.close(fd); return nil }
        noSigPipe(fd)
        return fd
    }

    /// A listener on 127.0.0.1 with a free port, for one connection.
    public static func listenLoopback() -> (fd: Int32, port: UInt16)? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = loopbackAddress(port: 0)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 1) == 0 else { Darwin.close(fd); return nil }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard named == 0 else { Darwin.close(fd); return nil }
        return (fd, UInt16(bigEndian: actual.sin_port))
    }

    /// Accept one connection within `timeout`, then close the listener.
    public static func acceptOnce(_ listener: Int32, timeout: TimeInterval) -> Int32? {
        defer { Darwin.close(listener) }
        var poller = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        guard poll(&poller, 1, Int32(timeout * 1000)) == 1 else { return nil }
        let fd = accept(listener, nil, nil)
        guard fd >= 0 else { return nil }
        noSigPipe(fd)
        return fd
    }

    /// Wake whatever blocks on `fd` (a read, an accept) without closing it.
    public static func shutdownSocket(_ fd: Int32) {
        _ = Darwin.shutdown(fd, SHUT_RDWR)
    }

    // MARK: - Private

    private static func copy(from: Int32, to: Int32) {
        let size = 64 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 1)
        defer { buffer.deallocate() }
        while true {
            let n = read(from, buffer, size)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return }
            var sent = 0
            while sent < n {
                let w = write(to, buffer + sent, n - sent)
                if w < 0, errno == EINTR { continue }
                guard w > 0 else { return }
                sent += w
            }
        }
    }

    private static func loopbackAddress(port: UInt16) -> sockaddr_in {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        return addr
    }

    /// A write to a socket whose reader is gone fails with EPIPE instead of
    /// raising SIGPIPE (which kills the process by default; the Go runtime in
    /// libtailscale passes it on to the default action on non-Go threads).
    private static func noSigPipe(_ fd: Int32) {
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }
}

/// Both directions of one splice: the first to end wakes the other
/// (shutdown, so neither fd is reused under a blocked read), the second
/// closes both.
private final class SplicePair: @unchecked Sendable {
    private let a: Int32
    private let b: Int32
    private let lock = NSLock()
    private var ended = 0

    init(a: Int32, b: Int32) {
        self.a = a
        self.b = b
    }

    func finish() {
        lock.lock()
        ended += 1
        let last = ended == 2
        lock.unlock()
        if last {
            Darwin.close(a)
            Darwin.close(b)
        } else {
            TailnetPipe.shutdownSocket(a)
            TailnetPipe.shutdownSocket(b)
        }
    }
}
