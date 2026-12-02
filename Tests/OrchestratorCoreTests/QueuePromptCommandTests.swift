import Darwin
import Foundation
import XCTest
import OrchestratorShared
@testable import OrchestratorCore

/// `queue_prompt` over a real control socket: target resolution and
/// validation, adding at the end / front, listing, and the compaction
/// `SessionStart` reaching the queue. Harness shape follows
/// `CompactTerminalCommandTests`.
@MainActor
final class QueuePromptCommandTests: XCTestCase {
    private var projectDir: URL!
    private var store: TerminalStore!
    private var broker: Broker!
    private var server: ControlServer!
    private var serverStarted = false
    private var socketPaths: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        TestNamespaceIsolation.activate()
        projectDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orc-queue-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        store = TerminalStore()
        broker = Broker()
        server = ControlServer(
            store: store,
            subagentStore: SubagentStore(),
            runConfigStore: RunConfigStore(),
            broker: broker
        )
    }

    override func tearDown() async throws {
        for path in socketPaths { unlink(path) }
        socketPaths = []
        if let projectDir { try? FileManager.default.removeItem(at: projectDir) }
        projectDir = nil
        store = nil
        broker = nil
        server = nil
        serverStarted = false
        try await super.tearDown()
    }

    func testQueuesForANamedWorkerAtEndAndFront() async throws {
        let root = makeRoot()
        let (manager, worker) = managerWithWorker(in: root)
        let first = try await queue(root, from: manager.id, id: "worker", text: "write the docs")
        XCTAssertTrue(first.ok, "\(first.error ?? "nil")")
        let second = try await queue(root, from: manager.id, id: worker.id.uuidString, text: "  run the linter  ", position: "front")
        XCTAssertTrue(second.ok, "\(second.error ?? "nil")")
        XCTAssertEqual(worker.promptQueue.map(\.text), ["run the linter", "write the docs"])
        let result = second.result?.value as? [String: Any]
        XCTAssertEqual((result?["queue"] as? [[String: Any]])?.count, 2)
        XCTAssertNotNil(result?["added_id"])
    }

    func testDefaultsToTheCallerAndListsWithoutText() async throws {
        let root = makeRoot()
        let (manager, _) = managerWithWorker(in: root)
        _ = try await queue(root, from: manager.id, id: nil, text: "after this, compact")
        XCTAssertEqual(manager.promptQueue.map(\.text), ["after this, compact"])
        let list = try await queue(root, from: manager.id, id: nil, text: nil)
        XCTAssertTrue(list.ok)
        XCTAssertEqual(manager.promptQueue.count, 1, "no text only lists")
        let queue = (list.result?.value as? [String: Any])?["queue"] as? [[String: Any]]
        XCTAssertEqual(queue?.first?["text"] as? String, "after this, compact")
    }

    func testRejectsShellsExternalsEmptyTextAndBadPosition() async throws {
        let root = makeRoot()
        let (manager, worker) = managerWithWorker(in: root)
        let shell = session(in: root, title: "shell-1", kind: .shell)
        manager.children.append(shell)
        shell.parent = manager
        let toShell = try await queue(root, from: manager.id, id: "shell-1", text: "x")
        XCTAssertTrue(toShell.error?.contains("not an agent terminal") == true, "\(toShell.error ?? "nil")")
        let empty = try await queue(root, from: manager.id, id: "worker", text: "   ")
        XCTAssertTrue(empty.error?.contains("empty") == true, "\(empty.error ?? "nil")")
        let bad = try await queue(root, from: manager.id, id: "worker", text: "x", position: "middle")
        XCTAssertTrue(bad.error?.contains("position") == true, "\(bad.error ?? "nil")")
        worker.externalHostPid = getpid()
        let external = try await queue(root, from: manager.id, id: "worker", text: "x")
        XCTAssertTrue(external.error?.contains("no PTY") == true, "\(external.error ?? "nil")")
        XCTAssertTrue(worker.promptQueue.isEmpty)
    }

    func testCompactionSessionStartReachesTheQueue() async throws {
        let root = makeRoot()
        let (_, worker) = managerWithWorker(in: root)
        worker.setRunningForTesting(true)
        store.promptQueue.add("continue with step 2", to: worker)
        worker.activity = .working
        _ = try await sessionStart(root, terminal: worker.id, source: "compact")
        XCTAssertEqual(worker.promptQueueHold, .busy, "mid-turn compaction: the turn's Stop decides")
        worker.activity = .finished
        _ = try await sessionStart(root, terminal: worker.id, source: "compact")
        XCTAssertNotNil(worker.promptQueueSendAt, "compaction ended the turn: countdown")
        store.promptQueue.cancelCountdown(worker)
    }

    // MARK: - Helpers

    private func queue(_ root: RootProject, from: UUID, id: String?, text: String?, position: String? = nil) async throws -> Response {
        var args: [String: AnyCodable] = ["from": AnyCodable(from.uuidString)]
        if let id { args["id"] = AnyCodable(id) }
        if let text { args["text"] = AnyCodable(text) }
        if let position { args["position"] = AnyCodable(position) }
        return try await roundTrip(socketPath: root.controlSocketPath,
                                   request: Request(cmd: "queue_prompt", args: args))
    }

    private func makeRoot() -> RootProject {
        let root = RootProject(id: UUID(), cwd: projectDir.path)
        store.roots.append(root)
        socketPaths.append(root.controlSocketPath)
        if !serverStarted {
            server.start()
            serverStarted = true
        }
        return root
    }

    private func session(in root: RootProject, title: String, kind: SessionKind) -> TerminalSession {
        TerminalSession(
            projectID: root.id,
            projectSocketPath: root.controlSocketPath,
            initialCwd: projectDir.path,
            customTitle: title,
            kind: kind
        )
    }

    /// A paused Claude "manager" under the root with a paused Claude
    /// "worker" child — the worker is in the manager's address book.
    private func managerWithWorker(in root: RootProject) -> (TerminalSession, TerminalSession) {
        let manager = session(in: root, title: "manager", kind: .claude)
        let worker = session(in: root, title: "worker", kind: .claude)
        root.children.append(manager)
        manager.children.append(worker)
        worker.parent = manager
        return (manager, worker)
    }

    private func sessionStart(_ root: RootProject, terminal: UUID, source: String?) async throws -> Response {
        var args: [String: AnyCodable] = [
            "terminal_id": AnyCodable(terminal.uuidString),
            "agent_session_id": AnyCodable(UUID().uuidString.lowercased()),
        ]
        if let source { args["source"] = AnyCodable(source) }
        return try await roundTrip(socketPath: root.controlSocketPath,
                                   request: Request(cmd: "set_agent_session", args: args))
    }

    private nonisolated func roundTrip(socketPath: String, request: Request) async throws -> Response {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Response, Error>) in
            DispatchQueue.global().async {
                do {
                    cont.resume(returning: try Self.blockingRoundTrip(socketPath: socketPath, request: request))
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private nonisolated static func blockingRoundTrip(socketPath: String, request: Request) throws -> Response {
        let fd = try connectWithRetry(socketPath: socketPath)
        defer { close(fd) }
        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)
        try payload.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = write(fd, raw.baseAddress!.advanced(by: sent), raw.count - sent)
                if n <= 0 { throw SockError.io(errno) }
                sent += n
            }
        }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while !buffer.contains(0x0A) {
            let n = read(fd, &chunk, chunk.count)
            if n < 0 { throw SockError.io(errno) }
            if n == 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
        }
        guard let nl = buffer.firstIndex(of: 0x0A) else { throw SockError.noResponse }
        return try JSONDecoder().decode(Response.self, from: buffer.subdata(in: buffer.startIndex..<nl))
    }

    private nonisolated static func connectWithRetry(socketPath: String) throws -> Int32 {
        let deadline = Date().addingTimeInterval(2.0)
        var lastErrno: Int32 = 0
        repeat {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw SockError.io(errno) }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = Array(socketPath.utf8)
            let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
            guard pathBytes.count < maxLen else { throw SockError.noResponse }
            withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cptr in
                    for (i, b) in pathBytes.enumerated() { cptr[i] = CChar(bitPattern: b) }
                    cptr[pathBytes.count] = 0
                }
            }
            let size = socklen_t(MemoryLayout<sockaddr_un>.size)
            let rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, size) }
            }
            if rc == 0 { return fd }
            lastErrno = errno
            close(fd)
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        throw SockError.io(lastErrno)
    }

    private enum SockError: Error {
        case io(Int32)
        case noResponse
    }
}
