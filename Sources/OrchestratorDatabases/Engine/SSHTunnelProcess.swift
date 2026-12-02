import Foundation
import OrchestratorShared

/// `ssh -N -L 127.0.0.1:<free port>:<db host>:<db port>` as a child process
/// owned by one session: started before the connect, stopped on close (or
/// when the session goes away). Output goes to a log under App Support
/// logs, never a pipe.
final class SSHTunnelProcess: @unchecked Sendable {
    let localPort: Int
    private let process: Process
    private let logPath: String

    private init(localPort: Int, process: Process, logPath: String) {
        self.localPort = localPort
        self.process = process
        self.logPath = logPath
    }

    deinit { stop() }

    /// Starts the tunnel and waits until its local end accepts connections.
    static func start(_ tunnel: SSHTunnel, to dbHost: String, port dbPort: Int, connectionID: UUID) async throws -> SSHTunnelProcess {
        let localPort = try freeLocalPort()
        let log = (LogPath.dir() as NSString).appendingPathComponent("db-tunnel-\(connectionID.uuidString.prefix(8)).log")
        FileManager.default.createFile(atPath: log, contents: nil)
        guard let handle = FileHandle(forWritingAtPath: log) else {
            throw DatabaseClientError("SSH tunnel: cannot write its log at \(log)")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = arguments(tunnel, localPort: localPort, dbHost: dbHost, dbPort: dbPort)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = handle
        process.terminationHandler = { _ in try? handle.close() }
        do {
            try process.run()
        } catch {
            throw DatabaseClientError("SSH tunnel: cannot run ssh: \(error.localizedDescription)")
        }
        let owned = SSHTunnelProcess(localPort: localPort, process: process, logPath: log)
        // Up to 15 s for the forward to come up; ssh exiting first is the
        // failure (refused key, unknown host, forward refused).
        for _ in 0..<75 {
            if !process.isRunning {
                throw DatabaseClientError("SSH tunnel to \(tunnel.host) failed: \(owned.logTail())")
            }
            if let probe = try? await WireChannel.connect(host: "127.0.0.1", port: localPort, timeout: .milliseconds(500)) {
                probe.close()
                return owned
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        owned.stop()
        throw DatabaseClientError("SSH tunnel to \(tunnel.host) did not open within 15 s: \(owned.logTail())")
    }

    static func arguments(_ tunnel: SSHTunnel, localPort: Int, dbHost: String, dbPort: Int) -> [String] {
        var args = ["-N", "-L", "127.0.0.1:\(localPort):\(dbHost):\(dbPort)",
                    "-o", "ExitOnForwardFailure=yes", "-o", "BatchMode=yes", "-o", "ServerAliveInterval=30"]
        if tunnel.port != 22 { args += ["-p", String(tunnel.port)] }
        if let identity = tunnel.identityFile, !identity.isEmpty { args += ["-i", (identity as NSString).expandingTildeInPath] }
        args.append(tunnel.user.map { "\($0)@\(tunnel.host)" } ?? tunnel.host)
        return args
    }

    func stop() {
        if process.isRunning { process.terminate() }
    }

    private func logTail() -> String {
        let text = (try? String(contentsOfFile: logPath, encoding: .utf8)) ?? ""
        let lines = text.split(separator: "\n").suffix(3).joined(separator: " ")
        return lines.isEmpty ? "ssh exited (see \(logPath))" : lines
    }

    /// A port the kernel picks on 127.0.0.1, released right away for ssh.
    private static func freeLocalPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw DatabaseClientError("SSH tunnel: no socket for a local port") }
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, len) == 0 && getsockname(fd, sa, &len) == 0
            }
        }
        guard bound else { throw DatabaseClientError("SSH tunnel: no free local port") }
        return Int(UInt16(bigEndian: addr.sin_port))
    }
}
