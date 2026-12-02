import Darwin
import Foundation
import OrchestratorShared

enum ClientError: Error, CustomStringConvertible {
    case connect(String)
    case io(String)
    case server(String)
    case protocolError(String)

    var description: String {
        switch self {
        case .connect(let s): return "connect: \(s)"
        case .io(let s): return "io: \(s)"
        case .server(let s): return "server: \(s)"
        case .protocolError(let s): return "protocol: \(s)"
        }
    }
}

final class Client: @unchecked Sendable {
    private let fd: Int32
    private var buffer = Data()

    init(socketPath: String) throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 { throw ClientError.connect(String(cString: strerror(errno))) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < maxLen else {
            close(fd)
            throw ClientError.connect("socket path too long")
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
            let err = String(cString: strerror(errno))
            close(fd)
            throw ClientError.connect(err)
        }
        self.fd = fd
    }

    deinit { close(fd) }

    func send(_ req: Request) throws {
        var data = try JSONEncoder().encode(req)
        data.append(0x0A)
        try data.withUnsafeBytes { raw in
            var remaining = raw.count
            var ptr = raw.baseAddress!
            while remaining > 0 {
                let written = Darwin.send(fd, ptr, remaining, 0)
                if written < 0 {
                    throw ClientError.io(String(cString: strerror(errno)))
                }
                remaining -= written
                ptr = ptr.advanced(by: written)
            }
        }
    }

    func readLine() throws -> Data? {
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                return line
            }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let n = chunk.withUnsafeMutableBytes { raw in
                Darwin.recv(fd, raw.baseAddress, raw.count, 0)
            }
            if n == 0 { return nil }
            if n < 0 { throw ClientError.io(String(cString: strerror(errno))) }
            buffer.append(Data(chunk[0..<n]))
        }
    }

    func request(_ req: Request) throws -> Response {
        try send(req)
        while let line = try readLine() {
            if let response = try? JSONDecoder().decode(Response.self, from: line), response.id == req.id {
                return response
            }
        }
        throw ClientError.io("eof")
    }

    /// Read until EOF, yielding each JSON line back to the caller.
    func streamLines(_ handler: (Data) throws -> Bool) throws {
        while let line = try readLine() {
            if try !handler(line) { return }
        }
    }
}

enum OrcEnv {
    /// Required env var — set by the Orchestrator-spawned shell to the
    /// calling project's socket path. No fallback per PRD FR-7: isolation
    /// breaks if any `orc` invocation could talk to the wrong socket.
    /// Returns nil if unset; callers decide how to fail.
    static var socketPath: String? {
        guard let s = ProcessInfo.processInfo.environment["ORCHESTRATOR_SOCKET"],
              !s.isEmpty else { return nil }
        return s
    }

    static var currentSessionID: UUID? {
        guard let s = ProcessInfo.processInfo.environment["ORCHESTRATOR_SESSION_ID"] else { return nil }
        return UUID(uuidString: s)
    }
}
