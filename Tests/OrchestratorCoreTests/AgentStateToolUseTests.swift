import Darwin
import Foundation
import XCTest
import OrchestratorShared
@testable import OrchestratorCore

/// Knowledge base analytics, the relay: from a PostToolUse hook payload (Claude Code's and
/// Grok Build's spellings) to the `agent_state` arguments `orc agent-state` sends, and from
/// that request over a real control socket to `ControlServer.toolUseObserver`.
@MainActor
final class AgentStateToolUseTests: XCTestCase {
    private var projectDir: URL!
    private var store: TerminalStore!
    private var server: ControlServer!
    private var root: RootProject!
    private var agent: TerminalSession!
    private var seen: [(project: UUID, session: UUID, event: AgentStateEvent)] = []

    override func setUp() async throws {
        try await super.setUp()
        TestNamespaceIsolation.activate()
        projectDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("orc-tooluse-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        store = TerminalStore()
        server = ControlServer(store: store, subagentStore: SubagentStore(), runConfigStore: RunConfigStore(), broker: Broker())
        root = RootProject(id: UUID(), cwd: projectDir.path)
        store.roots.append(root)
        agent = TerminalSession(projectID: root.id, projectSocketPath: root.controlSocketPath,
                                initialCwd: projectDir.path, customTitle: "worker", kind: .claude)
        root.children.append(agent)
        seen = []
        server.toolUseObserver = { [unowned self] project, session, event in
            self.seen.append((project, session, event))
        }
        server.start()
    }

    override func tearDown() async throws {
        if let root { unlink(root.controlSocketPath) }
        if let projectDir { try? FileManager.default.removeItem(at: projectDir) }
        (projectDir, store, server, root, agent) = (nil, nil, nil, nil, nil)
        try await super.tearDown()
    }

    // MARK: The payload → the fields

    private func fields(_ json: String) throws -> [String: String] {
        try XCTUnwrap(HookPayload(data: Data(json.utf8), environment: [:])).toolUseFields()
    }

    func testClaudeFileToolsRelayThePathAndThePattern() throws {
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"Read","cwd":"/w","tool_input":{"file_path":"/d/knowledge/a.md"}}"#),
                       ["file_path": "/d/knowledge/a.md"])
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"Edit","tool_input":{"file_path":"/w/Sources/x.swift","old_string":"a","new_string":"b"}}"#),
                       ["file_path": "/w/Sources/x.swift"])
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"Write","tool_input":{"file_path":"/d/knowledge/b.md","content":"secret text"}}"#),
                       ["file_path": "/d/knowledge/b.md"], "the file's text never leaves the hook")
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"NotebookEdit","tool_input":{"notebook_path":"/w/n.ipynb"}}"#),
                       ["file_path": "/w/n.ipynb"])
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"Grep","tool_input":{"pattern":"retry","path":"/d/knowledge"}}"#),
                       ["file_path": "/d/knowledge", "pattern": "retry"])
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"Glob","cwd":"/d/knowledge","tool_input":{"pattern":"*.md"}}"#),
                       ["file_path": "/d/knowledge", "pattern": "*.md"], "a search with no folder runs in the cwd")
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"Read","cwd":"/d","tool_input":{"file_path":"knowledge/a.md"}}"#),
                       ["file_path": "/d/knowledge/a.md"], "a relative path is resolved against the cwd")
    }

    func testGrokSpellingsComeOutUnderClaudesNames() throws {
        XCTAssertEqual(try fields(#"{"hookEventName":"post_tool_use","hook_event_name":"PostToolUse","toolName":"read_file","tool_name":"read_file","cwd":"/w","toolInput":{"path":"/d/knowledge/a.md"}}"#),
                       ["file_path": "/d/knowledge/a.md", "tool_name": "Read"])
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"search_replace","tool_input":{"path":"/w/Sources/x.swift"},"toolInput":{"path":"/w/Sources/x.swift"}}"#),
                       ["file_path": "/w/Sources/x.swift", "tool_name": "Edit"])
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"write","toolInput":{"path":"/d/knowledge/b.md","contents":"x"}}"#),
                       ["file_path": "/d/knowledge/b.md", "tool_name": "Write"])
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"grep","toolInput":{"pattern":"retry","path":"/d/knowledge"}}"#),
                       ["file_path": "/d/knowledge", "pattern": "retry", "tool_name": "Grep"])
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"run_terminal_command","cwd":"/w","toolInput":{"command":"cat /d/knowledge/a.md"}}"#),
                       ["command": "cat /d/knowledge/a.md", "cwd": "/w", "tool_name": "Bash"])
    }

    /// The tool inputs of grok 1.0.77, as its PostToolUse hook sent them (captured in the
    /// integrated QA of knowledge base analytics; results and ids left out).
    func testGrokBuildsRealPayloadsRelayTheFileAndTheFolder() throws {
        func grok(_ tool: String, _ input: String) -> String {
            #"{"hookEventName":"post_tool_use","cwd":"/w","workspaceRoot":"/w","permissionMode":"bypassPermissions","toolName":""# + tool
                + #"","toolInput":"# + input + #","toolInputTruncated":false,"hook_event_name":"PostToolUse","tool_name":""# + tool
                + #"","tool_input":"# + input + "}"
        }
        XCTAssertEqual(try fields(grok("read_file", #"{"target_file":"/d/knowledge/a.md"}"#)),
                       ["file_path": "/d/knowledge/a.md", "tool_name": "Read"])
        XCTAssertEqual(try fields(grok("grep", #"{"pattern":"realpath","path":"/d/knowledge"}"#)),
                       ["file_path": "/d/knowledge", "pattern": "realpath", "tool_name": "Grep"])
        XCTAssertEqual(try fields(grok("list_dir", #"{"target_directory":"/d/knowledge"}"#)),
                       ["file_path": "/d/knowledge", "tool_name": "Glob"], "the folder listed, not the cwd")
        XCTAssertEqual(try fields(grok("write", #"{"file_path":"/w/scratch.txt","content":"a"}"#)),
                       ["file_path": "/w/scratch.txt", "tool_name": "Write"])
        XCTAssertEqual(try fields(grok("search_replace", #"{"file_path":"/d/knowledge/a.md","old_string":"a","new_string":"b"}"#)),
                       ["file_path": "/d/knowledge/a.md", "tool_name": "Edit"])
        XCTAssertEqual(try fields(grok("read_file", #"{"target_file":"knowledge/a.md"}"#)),
                       ["file_path": "/w/knowledge/a.md", "tool_name": "Read"], "a relative file is resolved against the cwd")
    }

    /// D5 of `features/homework-check/decisions.md`: every command, for the read list (the
    /// app parses it and drops it; analytics keeps storing only those about the knowledge folder).
    func testEveryBashCommandIsRelayed() throws {
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"Bash","cwd":"/w","tool_input":{"command":"cat /d/knowledge/x.md"}}"#),
                       ["command": "cat /d/knowledge/x.md", "cwd": "/w"])
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"Bash","cwd":"/w","tool_input":{"command":"sed -n '1,40p' Sources/App.swift"}}"#),
                       ["command": "sed -n '1,40p' Sources/App.swift", "cwd": "/w"])
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"run_terminal_command","cwd":"/w","toolInput":{"command":"head README.md"}}"#),
                       ["command": "head README.md", "cwd": "/w", "tool_name": "Bash"])
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"Bash","cwd":"/w","tool_input":{}}"#), [:],
                       "a Bash call without a command sends nothing")
    }

    func testNothingForOtherToolsAndOtherEvents() throws {
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"WebFetch","tool_input":{"url":"https://example.com/knowledge"}}"#), [:])
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"mcp__orchestrator__docs_kb_show","tool_input":{"slug":"a"}}"#), [:])
        XCTAssertEqual(try fields(#"{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"/d/knowledge/a.md"}}"#), [:])
        XCTAssertEqual(try fields(#"{"hook_event_name":"Stop","last_assistant_message":"knowledge"}"#), [:])
        XCTAssertEqual(try fields(#"{"hook_event_name":"PostToolUse","tool_name":"Read"}"#), [:], "a payload without a tool input never fails")
    }

    func testValuesAreCapped() throws {
        let long = String(repeating: "k", count: 3000)
        let read = try fields(#"{"hook_event_name":"PostToolUse","tool_name":"Read","tool_input":{"file_path":"/\#(long)"}}"#)
        XCTAssertEqual(read["file_path"]?.count, 1024)
        let grep = try fields(#"{"hook_event_name":"PostToolUse","tool_name":"Grep","tool_input":{"pattern":"\#(long)","path":"/d"}}"#)
        XCTAssertEqual(grep["pattern"]?.count, 500)
        let bash = try fields(#"{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"cat knowledge/a.md \#(long)"}}"#)
        XCTAssertEqual(bash["command"]?.count, 1000)
    }

    // MARK: The request → the observer

    /// What `runAgentState` sends for this payload.
    private func send(_ json: String, terminal: UUID? = nil) async throws {
        let payload = try XCTUnwrap(HookPayload(data: Data(json.utf8), environment: [:]))
        var args: [String: AnyCodable] = [
            "session_id": AnyCodable((terminal ?? agent.id).uuidString),
            "event": AnyCodable(try XCTUnwrap(payload.eventName)),
        ]
        if let tool = payload.string("tool_name") { args["tool_name"] = AnyCodable(tool) }
        for (key, value) in payload.toolUseFields() { args[key] = AnyCodable(value) }
        let response = try await roundTrip(socketPath: root.controlSocketPath, request: Request(cmd: "agent_state", args: args))
        XCTAssertTrue(response.ok, response.error ?? "")
    }

    func testAPostToolUseReachesTheObserverWithItsFields() async throws {
        try await send(#"{"hook_event_name":"PostToolUse","tool_name":"Read","tool_input":{"file_path":"/d/knowledge/a.md"}}"#)
        try await send(#"{"hook_event_name":"PostToolUse","tool_name":"grep","toolInput":{"pattern":"retry","path":"/d/knowledge"}}"#)
        try await send(#"{"hook_event_name":"PostToolUse","tool_name":"Bash","cwd":"/w","tool_input":{"command":"cat /d/knowledge/x.md"}}"#)
        try await send(#"{"hook_event_name":"PostToolUse","tool_name":"Bash","cwd":"/w","tool_input":{"command":"ls -la"}}"#)
        XCTAssertEqual(seen.count, 4)
        XCTAssertTrue(seen.allSatisfy { $0.project == root.id && $0.session == agent.id })
        XCTAssertEqual(seen[0].event.toolName, "Read")
        XCTAssertEqual(seen[0].event.filePath, "/d/knowledge/a.md")
        XCTAssertNil(seen[0].event.pattern)
        XCTAssertEqual(seen[1].event.toolName, "Grep", "Grok's tool arrives under Claude's name")
        XCTAssertEqual(seen[1].event.filePath, "/d/knowledge")
        XCTAssertEqual(seen[1].event.pattern, "retry")
        XCTAssertEqual(seen[2].event.command, "cat /d/knowledge/x.md")
        XCTAssertEqual(seen[2].event.cwd, "/w")
        XCTAssertEqual(seen[3].event.toolName, "Bash")
        XCTAssertEqual(seen[3].event.command, "ls -la", "every command reaches the app (D5)")
        XCTAssertEqual(seen[3].event.cwd, "/w")
        XCTAssertEqual(agent.activity, .working, "the activity badge still follows the hook")
    }

    func testOnlyPostToolUseOfAKnownTerminalReachesTheObserver() async throws {
        try await send(#"{"hook_event_name":"UserPromptSubmit"}"#)
        try await send(#"{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion"}"#)
        try await send(#"{"hook_event_name":"Stop","last_assistant_message":"Done."}"#)
        try await send(#"{"hook_event_name":"PostToolUse","tool_name":"Read","tool_input":{"file_path":"/d/knowledge/a.md"}}"#, terminal: UUID())
        XCTAssertTrue(seen.isEmpty)
    }

    // MARK: Socket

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
