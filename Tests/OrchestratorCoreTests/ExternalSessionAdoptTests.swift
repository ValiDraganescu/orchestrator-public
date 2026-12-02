import Darwin
import Foundation
import XCTest
import OrchestratorShared
@testable import OrchestratorCore

/// Black-box tests for `adopt_external_session` — the control command that
/// lets a terminal Orchestrator did NOT spawn (an IDE tab running
/// `orc adopt`) join the team as an externally-hosted Claude session.
///
/// Same harness shape (and namespace-safety layers) as
/// `CreateWorktreeCommandTests`: a real `ControlServer` on a real AF_UNIX
/// listener for a temp project dir; the test round-trips JSON-line
/// envelopes over a raw client socket. Roots are appended to `store.roots`
/// directly (never `addRoot`) so no save is scheduled outside the tests
/// that explicitly exercise persistence.
@MainActor
final class ExternalSessionAdoptTests: XCTestCase {
    private var projectDir: URL!
    private var store: TerminalStore!
    private var server: ControlServer!
    private var serverStarted = false
    private var socketPaths: [String] = []
    private var hostProcesses: [Process] = []

    override func setUp() async throws {
        try await super.setUp()
        TestNamespaceIsolation.activate()
        projectDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orc-external-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        store = TerminalStore()
        server = ControlServer(
            store: store,
            subagentStore: SubagentStore(),
            runConfigStore: RunConfigStore(),
            broker: Broker()
        )
    }

    override func tearDown() async throws {
        for p in hostProcesses where p.isRunning {
            p.terminate()
        }
        for p in hostProcesses { p.waitUntilExit() }
        hostProcesses = []
        for path in socketPaths { unlink(path) }
        socketPaths = []
        if let projectDir { try? FileManager.default.removeItem(at: projectDir) }
        projectDir = nil
        store = nil
        server = nil
        serverStarted = false
        try await super.tearDown()
    }

    @discardableResult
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

    /// A disposable live process to stand in for the IDE-hosted worker.
    /// `/bin/sleep 60` — killed in tearDown if a test didn't already.
    private func spawnHostProcess() throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["60"]
        try p.run()
        hostProcesses.append(p)
        return p
    }

    // MARK: - Happy path

    func testAdoptRegistersExternalTeamMember() async throws {
        let root = makeRoot()
        let host = try spawnHostProcess()

        let response = try await roundTrip(
            socketPath: root.controlSocketPath,
            request: Request(cmd: "adopt_external_session", args: [
                "pid": AnyCodable(Int(host.processIdentifier)),
                "name": AnyCodable("idea-worker"),
            ])
        )
        XCTAssertTrue(response.ok, "adopt must succeed: \(response.error ?? "nil")")
        guard let result = response.result?.value as? [String: Any] else {
            return XCTFail("result missing")
        }
        XCTAssertEqual(result["external"] as? Bool, true)
        XCTAssertEqual(result["title"] as? String, "idea-worker")
        guard let idStr = result["id"] as? String, let id = UUID(uuidString: idStr) else {
            return XCTFail("id missing/invalid: \(result)")
        }
        guard let launch = result["launch_command"] as? String else {
            return XCTFail("launch_command missing: \(result)")
        }
        XCTAssertTrue(launch.hasPrefix("env CLAUDE_CODE_DISABLE_BG_EXIT_HANDOFF=1 'claude'"),
                      "launch command must be the standard quoted claude invocation: \(launch)")
        XCTAssertTrue(launch.contains("--dangerously-load-development-channels"),
                      "launch command must carry the base flags: \(launch)")

        // Tree state: external, running, claude-kind, direct child of root.
        guard let session = store.findSession(id) else {
            return XCTFail("adopted session not in store")
        }
        XCTAssertTrue(session.isExternal)
        XCTAssertTrue(session.isRunning)
        XCTAssertEqual(session.kind, .claude)
        XCTAssertEqual(session.externalHostPid, host.processIdentifier)
        XCTAssertTrue(root.children.contains { $0.id == id })

        // resume() must be a no-op for external sessions — no PTY of ours.
        session.resume(onCwdChange: { _ in }, onTerminate: {})
        XCTAssertNil(session.view, "resume() must not create a host view for an external session")
        XCTAssertTrue(session.isRunning, "resume() no-op must not disturb isRunning")
    }

    /// An IDE-hosted worker runs on the project's Claude profile: the
    /// launch command `orc adopt` execs carries `CLAUDE_CONFIG_DIR`.
    func testAdoptLaunchCommandCarriesProjectClaudeProfile() async throws {
        let root = makeRoot()
        let host = try spawnHostProcess()
        let profile = ClaudeProfile(name: "Work \(UUID().uuidString.prefix(4))", slug: "test-\(UUID().uuidString.prefix(8).lowercased())")
        ClaudeProfileStore.shared.registerForTesting(profile)
        defer { ClaudeProfileStore.shared.unregisterForTesting(profile.id) }
        root.claudeProfileID = profile.id

        let response = try await roundTrip(
            socketPath: root.controlSocketPath,
            request: Request(cmd: "adopt_external_session", args: [
                "pid": AnyCodable(Int(host.processIdentifier)),
            ])
        )
        XCTAssertTrue(response.ok, "\(response.error ?? "nil")")
        let result = response.result?.value as? [String: Any]
        let launch = result?["launch_command"] as? String ?? ""
        XCTAssertTrue(launch.hasPrefix("env CLAUDE_CODE_DISABLE_BG_EXIT_HANDOFF=1 CLAUDE_CONFIG_DIR='\(profile.configDir)' 'claude'"), launch)
        XCTAssertEqual(result?["claude_profile"] as? String, profile.name)
        XCTAssertEqual(root.children.first { $0.isExternal }?.claudeConfigDir, profile.configDir)

        // Back on the default: no prefix, no profile field.
        root.claudeProfileID = nil
        let plain = try await roundTrip(
            socketPath: root.controlSocketPath,
            request: Request(cmd: "adopt_external_session", args: [
                "pid": AnyCodable(Int(host.processIdentifier)),
            ])
        )
        XCTAssertTrue(plain.ok, "\(plain.error ?? "nil")")
        let plainResult = plain.result?.value as? [String: Any]
        XCTAssertTrue((plainResult?["launch_command"] as? String ?? "").hasPrefix("env CLAUDE_CODE_DISABLE_BG_EXIT_HANDOFF=1 'claude'"))
        XCTAssertNil(plainResult?["claude_profile"])
    }

    func testAdoptWithAgentFlagsRequiresAgentFile() async throws {
        let root = makeRoot()
        let host = try spawnHostProcess()

        // Missing agent file → structured rejection, no session added.
        let rejected = try await roundTrip(
            socketPath: root.controlSocketPath,
            request: Request(cmd: "adopt_external_session", args: [
                "pid": AnyCodable(Int(host.processIdentifier)),
                "agent": AnyCodable("no-such-agent"),
            ])
        )
        XCTAssertFalse(rejected.ok)
        XCTAssertTrue(rejected.error?.contains("agent not found") == true, "\(rejected.error ?? "nil")")
        XCTAssertTrue(root.children.isEmpty, "rejected adopt must not leave a tree entry")

        // With the agent file present, the launch command carries --agent.
        let agentsDir = projectDir.appendingPathComponent(".claude/agents")
        try FileManager.default.createDirectory(at: agentsDir, withIntermediateDirectories: true)
        try "---\nname: worker\ndescription: t\n---\nbody".write(
            to: agentsDir.appendingPathComponent("worker.md"), atomically: true, encoding: .utf8)

        let response = try await roundTrip(
            socketPath: root.controlSocketPath,
            request: Request(cmd: "adopt_external_session", args: [
                "pid": AnyCodable(Int(host.processIdentifier)),
                "agent": AnyCodable("worker"),
                "model": AnyCodable("sonnet"),
            ])
        )
        XCTAssertTrue(response.ok, "\(response.error ?? "nil")")
        let result = response.result?.value as? [String: Any]
        let launch = result?["launch_command"] as? String ?? ""
        XCTAssertTrue(launch.contains("'--agent' 'worker'"), "\(launch)")
        XCTAssertTrue(launch.contains("'--model' 'sonnet'"), "\(launch)")
        let session = root.children.first { $0.isExternal }
        XCTAssertEqual(session?.agent, "worker")
        XCTAssertEqual(session?.model, "sonnet")
    }

    func testAdoptLaunchCommandCarriesPromptExtension() async throws {
        let root = makeRoot()
        let host = try spawnHostProcess()

        // Same file the in-app spawn reads — the returned launch command
        // must be indistinguishable from what Orchestrator types into its
        // own PTYs, prompt extension included.
        let claudeDir = projectDir.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let extensionBody = "## Additional, mandatory rules:\n1. adopted spawns match in-app spawns"
        try extensionBody.write(
            to: claudeDir.appendingPathComponent("prompt-extension.md"),
            atomically: true, encoding: .utf8)

        let response = try await roundTrip(
            socketPath: root.controlSocketPath,
            request: Request(cmd: "adopt_external_session", args: [
                "pid": AnyCodable(Int(host.processIdentifier)),
            ])
        )
        XCTAssertTrue(response.ok, "\(response.error ?? "nil")")
        let result = response.result?.value as? [String: Any]
        let launch = result?["launch_command"] as? String ?? ""
        XCTAssertTrue(launch.contains("'--append-system-prompt'"), "\(launch)")
        XCTAssertTrue(launch.contains("adopted spawns match in-app spawns"),
                      "prompt-extension body must ride the launch command: \(launch)")
        XCTAssertTrue(launch.contains("'--dangerously-skip-permissions'"))
        XCTAssertTrue(launch.contains("'--chrome'"))
    }

    func testAdoptRequiresPid() async throws {
        let root = makeRoot()
        let response = try await roundTrip(
            socketPath: root.controlSocketPath,
            request: Request(cmd: "adopt_external_session", args: [:])
        )
        XCTAssertFalse(response.ok)
        XCTAssertTrue(response.error?.contains("pid required") == true, "\(response.error ?? "nil")")
    }

    // MARK: - Lifecycle

    func testCloseTerminalSigtermsExternalHost() async throws {
        let root = makeRoot()
        let host = try spawnHostProcess()

        let response = try await roundTrip(
            socketPath: root.controlSocketPath,
            request: Request(cmd: "adopt_external_session", args: [
                "pid": AnyCodable(Int(host.processIdentifier)),
            ])
        )
        let result = response.result?.value as? [String: Any]
        guard let idStr = result?["id"] as? String else { return XCTFail("no id") }

        let closeResp = try await roundTrip(
            socketPath: root.controlSocketPath,
            request: Request(cmd: "close_terminal", args: ["id": AnyCodable(idStr)])
        )
        XCTAssertTrue(closeResp.ok, "\(closeResp.error ?? "nil")")
        XCTAssertTrue(root.children.isEmpty, "closed external session must leave the tree")

        // SIGTERM must reach the host process (sleep exits on it).
        host.waitUntilExit()
        XCTAssertEqual(host.terminationReason, .uncaughtSignal)
    }

    func testReaperRemovesSessionWhoseHostDied() async throws {
        let root = makeRoot()
        let host = try spawnHostProcess()

        let response = try await roundTrip(
            socketPath: root.controlSocketPath,
            request: Request(cmd: "adopt_external_session", args: [
                "pid": AnyCodable(Int(host.processIdentifier)),
            ])
        )
        XCTAssertTrue(response.ok)
        XCTAssertEqual(root.children.count, 1)

        // Host alive → sweep must NOT reap.
        server.reapDeadExternalSessions()
        XCTAssertEqual(root.children.count, 1, "live host must survive the sweep")

        // Kill the host; once Foundation reaps the child the pid is gone.
        host.terminate()
        host.waitUntilExit()
        // waitUntilExit returns once Process has wait4'd the child, so the
        // pid no longer exists (no zombie window).
        server.reapDeadExternalSessions()
        XCTAssertTrue(root.children.isEmpty, "dead host must be reaped from the tree")
    }

    // MARK: - Persistence exclusion

    func testExternalSessionsAreNotPersistedAndSurviveReloadMerge() async throws {
        let root = makeRoot()
        let host = try spawnHostProcess()

        let response = try await roundTrip(
            socketPath: root.controlSocketPath,
            request: Request(cmd: "adopt_external_session", args: [
                "pid": AnyCodable(Int(host.processIdentifier)),
            ])
        )
        let result = response.result?.value as? [String: Any]
        guard let idStr = result?["id"] as? String, let id = UUID(uuidString: idStr) else {
            return XCTFail("no id")
        }

        // Flush a save (debounced 250ms) inside the isolated namespace and
        // read the file back: the external session must not be on disk.
        store.scheduleSave()
        try await Task.sleep(nanoseconds: 600_000_000)
        guard case .loaded(let state) = Persistence.load() else {
            return XCTFail("expected a loaded state.json in the test namespace")
        }
        let persistedRoot = state.roots.first { $0.id == root.id }
        XCTAssertNotNil(persistedRoot, "root itself must persist")
        XCTAssertTrue(persistedRoot?.children.isEmpty ?? false,
                      "external session must be filtered from persisted children")

        // The watcher's reload() merge reads that same file — the external
        // session must be carried through, not reaped (a reap would SIGTERM
        // the live host).
        store.reload()
        XCTAssertNotNil(store.findSession(id),
                        "reload merge must preserve the in-memory external session")
        XCTAssertTrue(host.isRunning, "reload must not signal the external host")
    }

    // MARK: - Socket round-trip (same shape as CreateWorktreeCommandTests)

    private nonisolated func roundTrip(
        socketPath: String,
        request: Request
    ) async throws -> Response {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Response, Error>) in
            DispatchQueue.global().async {
                do {
                    let resp = try Self.blockingRoundTrip(socketPath: socketPath, request: request)
                    cont.resume(returning: resp)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private nonisolated static func blockingRoundTrip(
        socketPath: String,
        request: Request
    ) throws -> Response {
        let fd = try connectWithRetry(socketPath: socketPath)
        defer { close(fd) }

        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)
        try payload.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = write(fd, raw.baseAddress!.advanced(by: sent), raw.count - sent)
                if n <= 0 { throw SockError.write(errno) }
                sent += n
            }
        }

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while !buffer.contains(0x0A) {
            let n = read(fd, &chunk, chunk.count)
            if n < 0 { throw SockError.read(errno) }
            if n == 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
        }
        guard let nl = buffer.firstIndex(of: 0x0A) else {
            throw SockError.noResponse
        }
        let line = buffer.subdata(in: buffer.startIndex..<nl)
        return try JSONDecoder().decode(Response.self, from: line)
    }

    private nonisolated static func connectWithRetry(socketPath: String) throws -> Int32 {
        let deadline = Date().addingTimeInterval(2.0)
        var lastErrno: Int32 = 0
        repeat {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw SockError.socket(errno) }

            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = Array(socketPath.utf8)
            let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
            guard pathBytes.count < maxLen else { throw SockError.pathTooLong }
            withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cptr in
                    for (i, b) in pathBytes.enumerated() { cptr[i] = CChar(bitPattern: b) }
                    cptr[pathBytes.count] = 0
                }
            }
            let size = socklen_t(MemoryLayout<sockaddr_un>.size)
            let rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, size)
                }
            }
            if rc == 0 { return fd }
            lastErrno = errno
            close(fd)
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        throw SockError.connect(lastErrno)
    }

    private enum SockError: Error {
        case socket(Int32)
        case connect(Int32)
        case write(Int32)
        case read(Int32)
        case pathTooLong
        case noResponse
    }
}
