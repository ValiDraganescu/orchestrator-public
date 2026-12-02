import Darwin
import Foundation
import OrchestratorShared

public enum MCPStatus: Equatable {
    case noProject
    case checking
    case online(latencyMs: Int)
    case offline(reason: String)
}

@MainActor
public final class MCPStatusProbe: ObservableObject {
    @Published public private(set) var status: MCPStatus = .noProject
    @Published public private(set) var lastCheck: Date?

    private var socketPath: String?
    private let interval: TimeInterval
    private var timer: Timer?
    private let probeQueue = DispatchQueue(label: "orchestrator.mcp-probe", qos: .utility)

    public init(interval: TimeInterval = 3.0) {
        self.interval = interval
    }

    /// Point the probe at a project's control socket. Pass `nil` to enter
    /// the "no project selected" state (probe stops, status = .noProject).
    /// Idempotent: calling with the same path is a no-op.
    public func setSocketPath(_ path: String?) {
        if path == socketPath { return }
        socketPath = path
        if path == nil {
            status = .noProject
            lastCheck = nil
        } else {
            status = .checking
            probeOnce()
        }
    }

    public func start() {
        guard timer == nil else { return }
        probeOnce()
        let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.probeOnce() }
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    public func probeOnce() {
        guard let path = socketPath else {
            status = .noProject
            return
        }
        probeQueue.async { [weak self] in
            let result = Self.probe(socketPath: path)
            Task { @MainActor in
                guard let self else { return }
                // Ignore stale results if the target changed mid-flight.
                guard self.socketPath == path else { return }
                self.status = result
                self.lastCheck = Date()
            }
        }
    }

    // MARK: - Probe

    /// Open a fresh socket, send a `list_agents` request, and wait for the response.
    /// Runs off the main thread; uses blocking POSIX I/O with a receive timeout.
    /// Internal so the doctor's control-socket check reuses the round trip.
    nonisolated static func probe(socketPath: String) -> MCPStatus {
        let start = Date()
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return .offline(reason: "socket() failed: \(errnoString())")
        }
        defer { close(fd) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < maxLen else {
            return .offline(reason: "socket path too long")
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cptr in
                for (i, b) in bytes.enumerated() { cptr[i] = CChar(bitPattern: b) }
                cptr[bytes.count] = 0
            }
        }

        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, size)
            }
        }
        if rc != 0 {
            let err = errnoString()
            if errno == ENOENT {
                return .offline(reason: "socket file missing (app not running?)")
            }
            if errno == ECONNREFUSED {
                return .offline(reason: "connection refused (listener dead)")
            }
            return .offline(reason: "connect: \(err)")
        }

        // 1.5s receive timeout so the probe never hangs the UI refresh cadence.
        var tv = timeval(tv_sec: 1, tv_usec: 500_000)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let reqID = UUID().uuidString
        let req = Request(id: reqID, cmd: "list_agents", args: nil)
        guard var data = try? JSONEncoder().encode(req) else {
            return .offline(reason: "encode failed")
        }
        data.append(0x0A)
        let sent: Int = data.withUnsafeBytes { raw in
            var remaining = raw.count
            var ptr = raw.baseAddress!
            while remaining > 0 {
                let n = Darwin.send(fd, ptr, remaining, 0)
                if n <= 0 { return raw.count - remaining }
                remaining -= n
                ptr = ptr.advanced(by: n)
            }
            return raw.count
        }
        if sent != data.count {
            return .offline(reason: "send truncated")
        }

        // Read one JSON line. We ignore unsolicited events and match by id.
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            let n = chunk.withUnsafeMutableBufferPointer { ptr -> Int in
                Darwin.recv(fd, ptr.baseAddress, ptr.count, 0)
            }
            if n <= 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return .offline(reason: "timed out waiting for response")
                }
                return .offline(reason: "recv closed without response")
            }
            buf.append(chunk, count: n)
            while let nl = buf.firstIndex(of: 0x0A) {
                let line = buf.subdata(in: buf.startIndex..<nl)
                buf.removeSubrange(buf.startIndex...nl)
                if let resp = try? JSONDecoder().decode(Response.self, from: line), resp.id == reqID {
                    if resp.ok {
                        let ms = Int(Date().timeIntervalSince(start) * 1000)
                        return .online(latencyMs: ms)
                    } else {
                        return .offline(reason: resp.error ?? "unknown error")
                    }
                }
                // Otherwise it was an event or an unrelated response — keep reading.
            }
        }
        return .offline(reason: "timed out waiting for response")
    }

    nonisolated private static func errnoString() -> String {
        String(cString: strerror(errno))
    }
}
