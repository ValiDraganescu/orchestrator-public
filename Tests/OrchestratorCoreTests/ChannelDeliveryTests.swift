import Darwin
import Foundation
import XCTest
import OrchestratorShared
@testable import OrchestratorCore

/// `send_message` over a real control socket: which subscriber counts as
/// the recipient's live Claude, the typed fallback when that Claude runs
/// without the channel, and the same-worktree address book.
///
/// The tree mirrors a manager working in a worktree with two workers
/// spawned into that same worktree (every one stamped with its path).
@MainActor
final class ChannelDeliveryTests: XCTestCase {
    private var store: TerminalStore!
    private var server: ControlServer!
    private var root: RootProject!
    private var manager: TerminalSession!
    private var workerA: TerminalSession!
    private var workerB: TerminalSession!
    private var held: [Int32] = []

    override func setUp() async throws {
        try await super.setUp()
        TestNamespaceIsolation.activate()
        store = TerminalStore()
        server = ControlServer(store: store, subagentStore: SubagentStore(),
                               runConfigStore: RunConfigStore(), broker: Broker())
        root = RootProject(id: UUID(), cwd: "/repo", defaultBranch: "main")
        let wt = "/repo-worktrees/variant"
        func agent(_ title: String, parent: TerminalSession?) -> TerminalSession {
            TerminalSession(projectID: root.id, projectSocketPath: root.controlSocketPath, parent: parent,
                            initialCwd: wt, customTitle: title, kind: .claude, worktreePath: wt,
                            worktreeBranch: "worktree/variant")
        }
        manager = agent("manager", parent: nil)
        workerA = agent("worker-a", parent: manager)
        workerB = agent("worker-b", parent: manager)
        manager.children = [workerA, workerB]
        root.children = [manager]
        store.roots.append(root)
        server.start()
    }

    override func tearDown() async throws {
        for fd in held { close(fd) }
        held = []
        unlink(root.controlSocketPath)
        store = nil
        server = nil
        try await super.tearDown()
    }

    // MARK: - Address book

    func testWorkerReachesSiblingInTheSameWorktree() async throws {
        let response = try await send(from: workerA, to: workerB.id.uuidString, type: "status")
        XCTAssertTrue(response.ok, response.error ?? "")
        let byName = try await send(from: workerA, to: "worker-b", type: "status")
        XCTAssertTrue(byName.ok, byName.error ?? "")
    }

    func testAgentInAnotherWorktreeReachesThisOne() async throws {
        let outsider = TerminalSession(projectID: root.id, projectSocketPath: root.controlSocketPath,
                                       initialCwd: "/repo-worktrees/other", customTitle: "outsider",
                                       kind: .claude, worktreePath: "/repo-worktrees/other")
        root.children.append(outsider)
        let byID = try await send(from: outsider, to: workerB.id.uuidString, type: "status")
        XCTAssertTrue(byID.ok, byID.error ?? "")
        let byName = try await send(from: outsider, to: "worker-b", type: "status").result?.dict ?? [:]
        XCTAssertEqual(byName["matched_sessions"] as? [String], [workerB.id.uuidString])
        let back = try await send(from: workerA, to: "outsider", type: "status").result?.dict ?? [:]
        XCTAssertEqual(back["matched_sessions"] as? [String], [outsider.id.uuidString])
    }

    /// Two managers each with a worker of the same name: a name resolves to
    /// the caller's own before anything elsewhere in the project.
    func testNameResolvesToTheCallersOwnWorktreeFirst() async throws {
        let other = TerminalSession(projectID: root.id, projectSocketPath: root.controlSocketPath,
                                    initialCwd: "/repo-worktrees/other", customTitle: "worker-b",
                                    kind: .claude, worktreePath: "/repo-worktrees/other")
        root.children.append(other)
        let mine = try await send(from: workerA, to: "worker-b", type: "status").result?.dict ?? [:]
        XCTAssertEqual(mine["matched_sessions"] as? [String], [workerB.id.uuidString])
        let theirs = try await send(from: other, to: "worker-b", type: "status").result?.dict ?? [:]
        XCTAssertEqual(theirs["matched_sessions"] as? [String], [other.id.uuidString])
    }

    // MARK: - Live subscriber

    func testPushCountsWhenTheLiveClaudeListens() async throws {
        try await subscribe(manager, channels: true)
        let result = try await send(from: workerA, to: manager.id.uuidString, type: "result").result?.dict ?? [:]
        XCTAssertEqual(result["delivered_to_subscribers"] as? Int, 1)
        XCTAssertEqual(result["typed_into_prompt"] as? Int, 0)
        XCTAssertEqual(manager.queuedMessageCount, 0)
    }

    /// Claude Code re-hosted the manager in its daemon without the channel
    /// flag: a second `orc mcp` subscribes for the same terminal. The old
    /// one still listens, but no longer runs the conversation.
    func testRehostedClaudeWithoutChannelGetsTheMessageTyped() async throws {
        try await subscribe(manager, channels: true)
        try await subscribe(manager, channels: false)
        let result = try await send(from: workerA, to: manager.id.uuidString, type: "result").result?.dict ?? [:]
        XCTAssertEqual(result["delivered_to_subscribers"] as? Int, 0)
        XCTAssertEqual(result["typed_into_prompt"] as? Int, 1)
        XCTAssertEqual(manager.queuedMessageCount, 1, "queued until the terminal can take input")
    }

    func testBootingRecipientIsNeitherPushedNorTyped() async throws {
        let result = try await send(from: manager, to: workerA.id.uuidString, type: "task").result?.dict ?? [:]
        XCTAssertEqual(result["delivered_to_subscribers"] as? Int, 0)
        XCTAssertEqual(result["typed_into_prompt"] as? Int, 0)
        XCTAssertEqual(workerA.queuedMessageCount, 0)
    }

    func testHostChannelsReadsTheLaunchFlag() {
        XCTAssertTrue(HostChannels.listens(arguments: ["claude", "--dangerously-load-development-channels", "server:orchestrator", "--chrome"]))
        XCTAssertTrue(HostChannels.listens(arguments: ["claude", "--channels=server:other,server:orchestrator"]))
        XCTAssertFalse(HostChannels.listens(arguments: ["claude", "--session-id", "x", "--resume", "y.jsonl", "--mcp-config", "{}"]))
        XCTAssertFalse(HostChannels.listens(arguments: ["claude", "--dangerously-load-development-channels", "server:other"]))
        XCTAssertNotNil(HostChannels.arguments(of: getpid()), "reads a live process's argv")
    }

    // MARK: - Socket helpers

    private func send(from: TerminalSession, to: String, type: String) async throws -> Response {
        try await request(Request(cmd: "send_message", args: [
            "from": AnyCodable(from.id.uuidString), "to": AnyCodable(to),
            "type": AnyCodable(type), "content": AnyCodable("hello"),
        ]), keepOpen: false)
    }

    /// A subscriber connection stays open for the rest of the test, like
    /// an `orc mcp`'s.
    private func subscribe(_ session: TerminalSession, channels: Bool) async throws {
        let response = try await request(Request(cmd: "subscribe", args: [
            "session_id": AnyCodable(session.id.uuidString), "channels": AnyCodable(channels),
        ]), keepOpen: true)
        XCTAssertTrue(response.ok, response.error ?? "")
    }

    private func request(_ request: Request, keepOpen: Bool) async throws -> Response {
        let path = root.controlSocketPath
        let (fd, response) = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Int32, Response), Error>) in
            DispatchQueue.global().async {
                do { cont.resume(returning: try Self.roundTrip(path: path, request: request)) }
                catch { cont.resume(throwing: error) }
            }
        }
        if keepOpen { held.append(fd) } else { close(fd) }
        return response
    }

    private nonisolated static func roundTrip(path: String, request: Request) throws -> (Int32, Response) {
        let fd = try connect(path)
        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)
        _ = payload.withUnsafeBytes { write(fd, $0.baseAddress!, $0.count) }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            // Events (`channel_message` pushes) can precede our response.
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                if let response = try? JSONDecoder().decode(Response.self, from: line), response.id == request.id {
                    return (fd, response)
                }
            }
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { close(fd); throw NSError(domain: "ChannelDeliveryTests", code: 1) }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }

    private nonisolated static func connect(_ path: String) throws -> Int32 {
        let deadline = Date().addingTimeInterval(2)
        repeat {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: 104) { c in
                    for (i, b) in path.utf8.enumerated() { c[i] = CChar(bitPattern: b) }
                    c[path.utf8.count] = 0
                }
            }
            let rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            if rc == 0 { return fd }
            close(fd)
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        throw NSError(domain: "ChannelDeliveryTests", code: 2)
    }
}
