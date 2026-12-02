import Darwin
import Foundation
import XCTest
import OrchestratorShared
@testable import OrchestratorCore

/// Black-box, hit-the-socket tests for the `create_worktree` control-socket
/// command (PRD_25 TASK_1). A real `ControlServer` opens a real AF_UNIX
/// listener for a real temp git repo; the test connects a raw client socket
/// and round-trips JSON-line `Request` / `Response` envelopes — no mocks of
/// internal collaborators.
///
/// Namespace safety — two layers, both load-bearing:
///   1. `TestNamespaceIsolation.activate()` (in `setUp`, before `TerminalStore`)
///      redirects EVERY persistence root — state.json, sockets, logs, vault —
///      under `~/Library/Application Support/OrchestratorCoreTests/`, so even
///      a `Persistence.save` could not reach the user's real `state.json`.
///   2. The test still never calls `TerminalStore.addRoot` (which would
///      `scheduleSave()`); `makeRoot()` appends a `RootProject` to
///      `store.roots` directly. Defense-in-depth — keeps the test from
///      writing a junk `state.json` even inside the isolated namespace, and
///      keeps the listener socket count to exactly what the test created.
/// `create_worktree`'s own `ProjectInitializer.initialize` call only ever
/// touches the temp worktree dir, never any namespace root.
///
/// What's asserted:
///   - happy path returns all four fields with the correct shape;
///   - the `.claude/` seed dirs are present at the returned
///     `worktree_path` — proves `ProjectInitializer.initialize` actually
///     ran — and no `.mcp.json` was written (the MCP server rides on
///     `--mcp-config`, so the worktree carries no unrelated config diff);
///   - each of the three failure classes surfaces as a structured `result`
///     field (`error` discriminant), not a string-match on `error`.
@MainActor
final class CreateWorktreeCommandTests: XCTestCase {
    private var repo: URL!
    private var store: TerminalStore!
    private var server: ControlServer!
    private var serverStarted = false
    private var socketPaths: [String] = []
    private var createdWorktreeRoots: [URL] = []

    override func setUp() async throws {
        try await super.setUp()
        // Redirect ALL persistence roots (state.json, sockets, logs, vault)
        // off the live `Orchestrator` namespace BEFORE any persistence path
        // is touched — must precede `TerminalStore()`. See
        // `TestNamespaceIsolation`.
        TestNamespaceIsolation.activate()
        repo = try makeTempGitRepo()
        store = TerminalStore()
        server = ControlServer(
            store: store,
            subagentStore: SubagentStore(),
            runConfigStore: RunConfigStore(),
            broker: Broker()
        )
        // NB: server.start() is deliberately NOT called here — it must run
        // AFTER the test's root is in `store.roots` so the listener opens.
        // See `makeRoot` / `startServerOnce`.
    }

    override func tearDown() async throws {
        // Drop the throwaway control socket(s) we bound in the live
        // sockets/ dir — they carry random UUIDs so they never shadowed a
        // real project, but leaving stale socket files is untidy.
        for path in socketPaths {
            unlink(path)
        }
        socketPaths = []
        if let repo {
            // The <project>-worktrees/ sibling dir holds every worktree the
            // tests created — remove it and the repo.
            let siblings = repo.deletingLastPathComponent()
                .appendingPathComponent(repo.lastPathComponent + "-worktrees")
            try? FileManager.default.removeItem(at: siblings)
            try? FileManager.default.removeItem(at: repo)
        }
        for wt in createdWorktreeRoots {
            try? FileManager.default.removeItem(at: wt)
        }
        createdWorktreeRoots = []
        repo = nil
        store = nil
        server = nil
        serverStarted = false
        try await super.tearDown()
    }

    /// Build a `RootProject` for the temp repo and register it on the store
    /// WITHOUT going through `addRoot` (which would call `Persistence.save`
    /// against the live `state.json` — see the namespace-safety note above).
    /// A fresh random UUID guarantees the listener socket can't collide with
    /// any real project. Starts the server once the root is in place.
    @discardableResult
    private func makeRoot(defaultBranch: String?) -> RootProject {
        let root = RootProject(id: UUID(), cwd: repo.path, defaultBranch: defaultBranch)
        store.roots.append(root)
        socketPaths.append(root.controlSocketPath)
        startServerOnce()
        return root
    }

    /// `ControlServer.start()` reads `store.roots` once and opens a listener
    /// per root; call it exactly once, after roots are appended.
    private func startServerOnce() {
        guard !serverStarted else { return }
        server.start()
        serverStarted = true
    }

    // MARK: - Happy path

    func testHappyPathReturnsAllFourFields() async throws {
        let root = makeRoot(defaultBranch: "main")

        let result = try await call(root: root, cmd: "create_worktree",
                                    args: ["hint": AnyCodable("PRD_25-foreman")])

        // Four-field success shape — no `error` discriminant.
        XCTAssertNil(result["error"], "happy path must not carry an error discriminant")
        guard let worktreePath = result["worktree_path"] as? String else {
            return XCTFail("worktree_path missing or not a string: \(result)")
        }
        guard let branch = result["branch"] as? String else {
            return XCTFail("branch missing or not a string: \(result)")
        }
        XCTAssertEqual(result["base"] as? String, "main",
                       "base must echo the resolved default branch")
        XCTAssertTrue(result.keys.contains("node_install_prefix"),
                      "node_install_prefix key must always be present (null for a non-Node repo)")
        // Temp repo has no package.json → null.
        XCTAssertTrue(result["node_install_prefix"] is NSNull,
                      "non-Node repo must report node_install_prefix as null")

        // `Worktrees.sanitizeSlug` collapses `_` to `-` (underscores aren't
        // safe-everywhere in branch names) — `PRD_25-foreman` → `PRD-25-foreman`.
        XCTAssertTrue(branch.hasPrefix("worktree/PRD-25-foreman-"),
                      "branch must be under the worktree/ namespace and carry the sanitized hint slug: \(branch)")
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktreePath, isDirectory: &isDir)
                      && isDir.boolValue,
                      "returned worktree_path must exist on disk as a directory")
        createdWorktreeRoots.append(URL(fileURLWithPath: worktreePath))
    }

    func testHappyPathSeedsClaudeDirWithoutMcpJson() async throws {
        let root = makeRoot(defaultBranch: "main")

        let result = try await call(root: root, cmd: "create_worktree")
        guard let worktreePath = result["worktree_path"] as? String else {
            return XCTFail("worktree_path missing: \(result)")
        }
        createdWorktreeRoots.append(URL(fileURLWithPath: worktreePath))

        // ProjectInitializer ran: .claude/ seed dirs present.
        let claudeDir = URL(fileURLWithPath: worktreePath).appendingPathComponent(".claude")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: claudeDir.appendingPathComponent("agents").path),
                      ".claude/agents/ must be seeded in the worktree")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: claudeDir.appendingPathComponent("skills").path),
                      ".claude/skills/ must be seeded in the worktree")

        // The orchestrator MCP server is injected per launch, never written
        // into the working tree.
        let mcpURL = URL(fileURLWithPath: worktreePath).appendingPathComponent(".mcp.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: mcpURL.path),
                       "create_worktree must not write .mcp.json into the worktree")
    }

    func testExplicitBaseOverridesDefaultBranch() async throws {
        // Create a second branch and fork off it explicitly. The default
        // branch is left unset, so a successful create proves `base` wins.
        try runGit(["branch", "feature/x"], in: repo)
        let root = makeRoot(defaultBranch: nil)

        let result = try await call(root: root, cmd: "create_worktree",
                                    args: ["base": AnyCodable("feature/x")])
        XCTAssertNil(result["error"], "explicit base must bypass the default-branch gate: \(result)")
        XCTAssertEqual(result["base"] as? String, "feature/x")
        if let worktreePath = result["worktree_path"] as? String {
            createdWorktreeRoots.append(URL(fileURLWithPath: worktreePath))
        }
    }

    // MARK: - Structured error classes

    func testDefaultBranchUnsetSurfacesAsStructuredError() async throws {
        let root = makeRoot(defaultBranch: nil)

        let result = try await call(root: root, cmd: "create_worktree")
        XCTAssertEqual(result["error"] as? String, "default_branch_unset",
                       "nil defaultBranch must surface the default_branch_unset class")
        XCTAssertNil(result["worktree_path"],
                     "no worktree must be created on a default_branch_unset failure")
    }

    func testDefaultBranchStaleSurfacesAsStructuredError() async throws {
        let root = makeRoot(defaultBranch: "branch-that-does-not-exist")

        let result = try await call(root: root, cmd: "create_worktree")
        XCTAssertEqual(result["error"] as? String, "default_branch_stale",
                       "a configured-but-missing branch must surface default_branch_stale")
        XCTAssertNil(result["worktree_path"],
                     "no worktree must be created on a default_branch_stale failure")
    }

    func testWorktreeCreateFailedSurfacesAsStructuredError() async throws {
        // An explicit `base` that does not resolve to a ref makes
        // `Worktrees.create` exit non-zero → worktree_create_failed.
        let root = makeRoot(defaultBranch: nil)

        let result = try await call(root: root, cmd: "create_worktree",
                                    args: ["base": AnyCodable("no-such-ref")])
        XCTAssertEqual(result["error"] as? String, "worktree_create_failed",
                       "a non-resolving base must surface worktree_create_failed")
        XCTAssertNotNil(result["message"],
                        "worktree_create_failed must wrap the underlying git message")
    }

    // MARK: - Base sync

    /// The base is brought up to date with its remote before forking: a
    /// commit pushed by someone else lands in the main checkout's `main`
    /// and in the new worktree.
    func testForksFromRemoteTipAfterSync() async throws {
        let parent = repo.deletingLastPathComponent()
        let remote = parent.appendingPathComponent("\(repo.lastPathComponent)-remote.git")
        let other = parent.appendingPathComponent("\(repo.lastPathComponent)-other")
        createdWorktreeRoots += [remote, other]
        try runGit(["init", "-q", "--bare", "-b", "main", remote.path], in: parent)
        try runGit(["remote", "add", "origin", remote.path], in: repo)
        try runGit(["push", "-q", "-u", "origin", "main"], in: repo)
        try runGit(["clone", "-q", remote.path, other.path], in: parent)
        try runGit(["-c", "user.email=o@o", "-c", "user.name=O", "-c", "commit.gpgsign=false",
                    "commit", "-q", "--allow-empty", "-m", "pushed elsewhere"], in: other)
        try runGit(["push", "-q", "origin", "main"], in: other)
        let remoteTip = try runGit(["rev-parse", "HEAD"], in: other).trimmingCharacters(in: .whitespacesAndNewlines)

        let root = makeRoot(defaultBranch: "main")
        let result = try await call(root: root, cmd: "create_worktree", args: ["hint": AnyCodable("synced")])
        guard let path = result["worktree_path"] as? String else { return XCTFail("no worktree: \(result)") }
        XCTAssertEqual(result["base_up_to_date"] as? Bool, true)
        XCTAssertEqual(try runGit(["rev-parse", "HEAD"], in: URL(fileURLWithPath: path)).trimmingCharacters(in: .whitespacesAndNewlines), remoteTip)
        XCTAssertEqual(try runGit(["rev-parse", "main"], in: repo).trimmingCharacters(in: .whitespacesAndNewlines), remoteTip)
    }

    // MARK: - IDEA "in Worktree" flow (orc worktree → orc adopt)

    /// `orc worktree` without `--base` sends `base_from_current_branch`:
    /// the fork base is the main checkout's checked-out branch, even when
    /// the project has no default branch configured.
    func testBaseFromCurrentBranchForksFromCheckedOutBranch() async throws {
        try runGit(["checkout", "-q", "-b", "feature/idea"], in: repo)
        let root = makeRoot(defaultBranch: nil)

        let result = try await call(root: root, cmd: "create_worktree", args: [
            "hint": AnyCodable("claude"),
            "base_from_current_branch": AnyCodable(true),
        ])
        XCTAssertNil(result["error"], "must not fall back to the unset default branch: \(result)")
        XCTAssertEqual(result["base"] as? String, "feature/idea")
    }

    /// A worker adopted inside a worktree is stamped as a worktree session;
    /// when its host dies the reaper keeps it as a paused in-app session
    /// (the only Merge & Cleanup handle) instead of removing the row.
    func testAdoptInsideWorktreeStampsFieldsAndSurvivesHostDeath() async throws {
        let root = makeRoot(defaultBranch: "main")
        let created = try await call(root: root, cmd: "create_worktree", args: [
            "hint": AnyCodable("idea"),
        ])
        guard let wtPath = created["worktree_path"] as? String,
              let branch = created["branch"] as? String else {
            return XCTFail("create_worktree failed: \(created)")
        }

        let host = Process()
        host.executableURL = URL(fileURLWithPath: "/bin/sleep")
        host.arguments = ["60"]
        try host.run()
        defer { if host.isRunning { host.terminate(); host.waitUntilExit() } }

        let adopted = try await call(root: root, cmd: "adopt_external_session", args: [
            "pid": AnyCodable(Int(host.processIdentifier)),
            "cwd": AnyCodable(wtPath),
            "worktree_forked_from": AnyCodable("main"),
        ])
        guard let idStr = adopted["id"] as? String, let id = UUID(uuidString: idStr),
              let session = store.findSession(id) else {
            return XCTFail("adopt failed: \(adopted)")
        }
        XCTAssertTrue(session.isExternal)
        XCTAssertEqual(session.worktreePath, wtPath)
        XCTAssertEqual(session.worktreeBranch, branch)
        XCTAssertEqual(session.worktreeForkedFrom, "main")
        XCTAssertEqual(session.customTitle, "wt:" + String(branch.split(separator: "/").last!))

        host.terminate()
        host.waitUntilExit()
        server.reapDeadExternalSessions()
        XCTAssertTrue(root.children.contains { $0.id == id }, "worktree session must survive host death")
        XCTAssertFalse(session.isExternal, "detached session is an ordinary in-app session")
        XCTAssertFalse(session.isRunning, "detached session is paused")
        XCTAssertEqual(session.worktreePath, wtPath)
    }

    // MARK: - Socket round-trip

    /// Send one `Request` over a fresh AF_UNIX client connection to the
    /// project's control socket and return the decoded `Response.result`
    /// dict. Fails the test on any transport/decoding error or `ok == false`.
    private func call(
        root: RootProject,
        cmd: String,
        args: [String: AnyCodable] = [:]
    ) async throws -> [String: Any] {
        let response = try await roundTrip(
            socketPath: root.controlSocketPath,
            request: Request(cmd: cmd, args: args.isEmpty ? nil : args)
        )
        XCTAssertTrue(response.ok,
                      "create_worktree must answer ok:true even for structured failures — error: \(response.error ?? "nil")")
        guard let dict = response.result?.dict else {
            XCTFail("response.result was not a dict: \(String(describing: response.result))")
            return [:]
        }
        return dict
    }

    /// Blocking AF_UNIX round-trip: connect, write one JSON line, read until
    /// newline, decode a `Response`. Runs the socket I/O on a detached
    /// thread so the @MainActor server queue is free to service it.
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
        // The listener opens asynchronously off addRoot; retry connect for
        // up to ~2s so the test isn't racy on a cold socket.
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

    // MARK: - git fixture helpers

    private func makeTempGitRepo() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("orc-create-worktree-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try runGit(["init", "-q", "-b", "main"], in: base)
        try runGit(["config", "user.email", "test@orchestrator.local"], in: base)
        try runGit(["config", "user.name", "Orchestrator Tests"], in: base)
        try runGit(["config", "commit.gpgsign", "false"], in: base)
        let seed = base.appendingPathComponent("README.md")
        try "seed\n".write(to: seed, atomically: true, encoding: .utf8)
        try runGit(["add", "README.md"], in: base)
        try runGit(["commit", "-q", "-m", "seed"], in: base)
        return base
    }

    @discardableResult
    private func runGit(_ args: [String], in repo: URL) throws -> String {
        let p = Process()
        p.launchPath = "/usr/bin/env"
        p.arguments = ["git"] + args
        p.currentDirectoryURL = repo
        let out = Pipe()
        let err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let stderr = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "CreateWorktreeCommandTests.git", code: Int(p.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")) failed: \(stderr)"])
        }
        return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
}
