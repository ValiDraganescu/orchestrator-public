import Darwin
import Foundation
import XCTest
import OrchestratorShared
@testable import OrchestratorCore

/// `compact_terminal` + the `SessionStart(source: compact)` completion notice.
///
/// The typing itself needs a live PTY (a real Claude) and was verified by
/// hand against Claude Code 2.1.280; these tests cover everything around it:
/// the typed line, target validation over a real socket, and the ledger →
/// channel notice when `set_agent_session` reports `source: compact`.
/// Harness shape follows `ExternalSessionAdoptTests`.
@MainActor
final class CompactTerminalCommandTests: XCTestCase {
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
            .appendingPathComponent("orc-compact-\(UUID().uuidString.prefix(8))")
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

    // MARK: - Typed line

    func testCommandLineWithoutInstructions() {
        XCTAssertEqual(ClaudeCompaction.commandLine(instructions: nil), "/compact")
        XCTAssertEqual(ClaudeCompaction.commandLine(instructions: "  \n "), "/compact")
    }

    func testCommandLineFlattensAndStripsControlCharacters() {
        // A newline would submit early; ESC would interrupt a running turn.
        XCTAssertEqual(
            ClaudeCompaction.commandLine(instructions: "keep the plan\nand\r\nthe \u{1b}[Bfailing test\t output"),
            "/compact keep the plan and the [Bfailing test output"
        )
    }

    // MARK: - Ledger

    func testLedgerTakeDrainsAndExpires() {
        let ledger = CompactionLedger()
        let target = UUID(), requester = UUID()
        let t0 = Date()
        ledger.record(target: target, requester: requester, at: t0)
        XCTAssertEqual(ledger.take(target: target, at: t0.addingTimeInterval(5)).map(\.requester), [requester])
        XCTAssertTrue(ledger.take(target: target, at: t0.addingTimeInterval(6)).isEmpty, "take must drain")

        ledger.record(target: target, requester: requester, at: t0)
        XCTAssertTrue(ledger.take(target: target, at: t0.addingTimeInterval(CompactionLedger.ttl + 1)).isEmpty,
                      "a request that never completed must not fire on a much later compaction")
    }

    // MARK: - Target validation

    func testRejectsPausedClaudeTerminal() async throws {
        let root = makeRoot()
        let (manager, worker) = managerWithWorker(in: root)
        let response = try await compact(root, from: manager.id, id: worker.id.uuidString)
        XCTAssertFalse(response.ok)
        XCTAssertTrue(response.error?.contains("paused") == true, "\(response.error ?? "nil")")
        XCTAssertEqual(server.compactions.pendingCount(target: worker.id), 0, "a rejected request must not be recorded")
    }

    func testRejectsPlainShell() async throws {
        let root = makeRoot()
        let (manager, _) = managerWithWorker(in: root)
        let shell = session(in: root, title: "shell-1", kind: .shell)
        manager.children.append(shell)
        shell.parent = manager
        let response = try await compact(root, from: manager.id, id: "shell-1")
        XCTAssertFalse(response.ok)
        XCTAssertTrue(response.error?.contains("not a Claude terminal") == true, "\(response.error ?? "nil")")
    }

    func testRejectsExternalSession() async throws {
        let root = makeRoot()
        let (manager, worker) = managerWithWorker(in: root)
        worker.externalHostPid = getpid()
        let response = try await compact(root, from: manager.id, id: worker.id.uuidString)
        XCTAssertFalse(response.ok)
        XCTAssertTrue(response.error?.contains("no PTY") == true, "\(response.error ?? "nil")")
    }

    func testDefaultsToCallerWhenIdOmitted() async throws {
        let root = makeRoot()
        let (manager, _) = managerWithWorker(in: root)
        let response = try await compact(root, from: manager.id, id: nil)
        XCTAssertFalse(response.ok)
        XCTAssertTrue(response.error?.contains("manager is paused") == true,
                      "no id → the caller itself: \(response.error ?? "nil")")
    }

    func testRejectsUnknownTarget() async throws {
        let root = makeRoot()
        let (manager, _) = managerWithWorker(in: root)
        let response = try await compact(root, from: manager.id, id: "nobody")
        XCTAssertFalse(response.ok)
        XCTAssertTrue(response.error?.contains("no terminal matches") == true, "\(response.error ?? "nil")")
    }

    // MARK: - Completion notice

    func testCompactSessionStartNotifiesRequester() async throws {
        let root = makeRoot()
        let (manager, worker) = managerWithWorker(in: root)
        server.compactions.record(target: worker.id, requester: manager.id)

        let ok = try await sessionStart(root, terminal: worker.id, source: "compact")
        XCTAssertTrue(ok.ok, "\(ok.error ?? "nil")")

        let inbox = broker.recent(projectID: root.id, sessionID: manager.id, limit: 10)
        XCTAssertEqual(inbox.count, 1)
        XCTAssertEqual(inbox.first?.type, "status")
        XCTAssertTrue(inbox.first?.content.hasPrefix("COMPACTED: worker") == true, "\(inbox.first?.content ?? "nil")")
        XCTAssertEqual(inbox.first?.from, ControlServer.managerAddress(title: "worker", sessionID: worker.id))
        XCTAssertEqual(server.compactions.pendingCount(target: worker.id), 0)
    }

    func testSelfCompactionNoticeTellsAgentToContinue() async throws {
        let root = makeRoot()
        let (manager, _) = managerWithWorker(in: root)
        server.compactions.record(target: manager.id, requester: manager.id)
        _ = try await sessionStart(root, terminal: manager.id, source: "compact")
        let inbox = broker.recent(projectID: root.id, sessionID: manager.id, limit: 10)
        XCTAssertEqual(inbox.count, 1)
        XCTAssertTrue(inbox.first?.content.contains("Continue your current task") == true)
    }

    func testNonCompactSessionStartKeepsRequestPending() async throws {
        let root = makeRoot()
        let (manager, worker) = managerWithWorker(in: root)
        server.compactions.record(target: worker.id, requester: manager.id)
        _ = try await sessionStart(root, terminal: worker.id, source: "startup")
        _ = try await sessionStart(root, terminal: worker.id, source: nil)
        XCTAssertTrue(broker.recent(projectID: root.id, sessionID: manager.id, limit: 10).isEmpty)
        XCTAssertEqual(server.compactions.pendingCount(target: worker.id), 1)
    }

    func testUnrequestedCompactionIsSilent() async throws {
        // Auto-compaction with nobody waiting must not message anyone.
        let root = makeRoot()
        let (manager, worker) = managerWithWorker(in: root)
        _ = try await sessionStart(root, terminal: worker.id, source: "compact")
        XCTAssertTrue(broker.recent(projectID: root.id, sessionID: manager.id, limit: 10).isEmpty)
    }

    // MARK: - Helpers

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

    private func compact(_ root: RootProject, from: UUID, id: String?) async throws -> Response {
        var args: [String: AnyCodable] = ["from": AnyCodable(from.uuidString)]
        if let id { args["id"] = AnyCodable(id) }
        return try await roundTrip(socketPath: root.controlSocketPath,
                                   request: Request(cmd: "compact_terminal", args: args))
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
