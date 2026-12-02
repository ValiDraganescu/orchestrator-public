import Foundation
import XCTest
import OrchestratorShared
@testable import OrchestratorCore

/// `ask_grok` (AskGrok/): validation, the grok argv and environment, reading
/// the NDJSON stream back, and a full run against a fake `grok` script.
/// `testLiveResearch` asks the real Grok a question that needs X and the web;
/// it only runs with `ASK_GROK_LIVE=1`.
final class AskGrokTests: XCTestCase {
    private var tmp: String!

    override func setUp() async throws {
        try await super.setUp()
        TestNamespaceIsolation.activate()
        tmp = (NSTemporaryDirectory() as NSString).appendingPathComponent("orc-grok-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tmp { try? FileManager.default.removeItem(atPath: tmp) }
        try await super.tearDown()
    }

    // MARK: - Request

    func testDefaults() throws {
        let r = try AskGrok.Request(args: ["question": AnyCodable("  What changed in Bun 1.4?  ")])
        XCTAssertEqual(r.question, "What changed in Bun 1.4?")
        XCTAssertNil(r.sessionID)
        XCTAssertNil(r.model)
    }

    func testRejectsBadInput() {
        XCTAssertThrowsError(try AskGrok.Request(args: ["question": AnyCodable("   ")]))
        XCTAssertThrowsError(try AskGrok.Request(args: [:]))
        XCTAssertThrowsError(try AskGrok.Request(args: ["question": AnyCodable("q"), "effort": AnyCodable("max")]))
        XCTAssertThrowsError(try AskGrok.Request(args: ["question": AnyCodable("q"), "session_id": AnyCodable("--yolo")]))
        XCTAssertThrowsError(try AskGrok.Request(args: ["question": AnyCodable("q"), "model": AnyCodable("--model x")]))
        XCTAssertThrowsError(try AskGrok.Request(args: ["question": AnyCodable(String(repeating: "a", count: 50_001))]))
    }

    func testArguments() throws {
        let fresh = try AskGrok.Request(args: ["question": AnyCodable("q"), "effort": AnyCodable("LOW")])
        let args = AskGrok.arguments(fresh, promptFile: "/tmp/q.md")
        XCTAssertEqual(value(after: "--prompt-file", in: args), "/tmp/q.md")
        XCTAssertEqual(value(after: "--tools", in: args), "web_search,web_fetch,x_search")
        XCTAssertEqual(value(after: "--effort", in: args), "low")
        XCTAssertEqual(value(after: "--output-format", in: args), "streaming-messages-json")
        XCTAssertTrue(args.contains("--verbatim"))
        XCTAssertTrue(value(after: "--disallowed-tools", in: args)?.contains("run_terminal_command") ?? false)
        XCTAssertFalse(args.contains("--resume"))
        XCTAssertFalse(args.contains("--model"))
        XCTAssertFalse(args.contains("q"), "the question goes through the prompt file, never argv")

        let followUp = try AskGrok.Request(args: [
            "question": AnyCodable("and on X?"),
            "session_id": AnyCodable("01A0FCE1-9038-7301-8A51-10BFAD9438B3"),
            "model": AnyCodable("grok-4.7"),
        ])
        let more = AskGrok.arguments(followUp, promptFile: "/tmp/q.md")
        XCTAssertEqual(value(after: "--resume", in: more), "01a0fce1-9038-7301-8a51-10bfad9438b3")
        XCTAssertEqual(value(after: "--model", in: more), "grok-4.7")
    }

    func testEnvironmentScrubsOrchestratorVariables() {
        let env = AskGrok.environment([
            "ORCHESTRATOR_SOCKET": "/x.sock",
            "ORCHESTRATOR_SESSION_ID": "abc",
            "HOME": "/Users/me",
            "PATH": "/usr/bin:/opt/x",
        ], binary: "/Users/me/.grok/bin/grok")
        XCTAssertNil(env["ORCHESTRATOR_SOCKET"])
        XCTAssertNil(env["ORCHESTRATOR_SESSION_ID"])
        XCTAssertEqual(env["HOME"], "/Users/me")
        XCTAssertEqual(env["PATH"], "/Users/me/.grok/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/x")
    }

    // MARK: - Stream

    /// The shapes a real run emits (trimmed from a recorded stream).
    static let stream = [
        #"{"type":"system","subtype":"init","session_id":"s-1","model":"grok-4.7"}"#,
        #"{"type":"assistant","message":{"content":[{"type":"server_tool_use","id":"w1","name":"web_search","input":{"query":"bun latest release"}},{"type":"web_search_tool_result","tool_use_id":"w1","content":[{"type":"web_search_result","url":"https://bun.com/blog","title":"Bun"}]},{"type":"tool_use","id":"x1","name":"X search:","input":{"variant":"XSearch","backend":true}}]}}"#,
        #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"x1","content":"{\"input\":\"{\\\"query\\\":\\\"from:bunjavascript release\\\",\\\"limit\\\":\\\"5\\\"}\",\"name\":\"x_keyword_search\"}","is_error":false}]}}"#,
        #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"f1","name":"web_fetch","input":{"url":"https://github.com/oven-sh/bun/releases"}}]}}"#,
        #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"f1","content":"{\"type\":\"WebFetch\"}","is_error":false},{"type":"tool_result","tool_use_id":"x2","content":"{\"input\":\"{\\\"post_id\\\":\\\"2096118228435251696\\\"}\",\"name\":\"x_thread_fetch\"}","is_error":false}]}}"#,
        #"{"type":"result","subtype":"success","is_error":false,"duration_ms":20372,"num_turns":3,"result":"Bun 1.4.2 (https://x.com/bunjavascript/status/2096118228435251696, https://twitter.com/bunjavascript/status/2096118228435251696). Again: https://x.com/bunjavascript/status/2096118228435251696","total_cost_usd":0.1187,"session_id":"01a0fce1-9038-7301-8a51-10bfad9438b3"}"#,
    ].joined(separator: "\n")

    func testParsesAnswerAndTrail() throws {
        let a = try XCTUnwrap(AskGrokAnswer.parse(ndjson: Self.stream))
        XCTAssertTrue(a.text.hasPrefix("Bun 1.4.2"))
        XCTAssertEqual(a.sessionID, "01a0fce1-9038-7301-8a51-10bfad9438b3")
        XCTAssertFalse(a.isError)
        XCTAssertEqual(a.costUSD ?? 0, 0.1187, accuracy: 1e-9)
        XCTAssertEqual(a.durationMS, 20372)
        XCTAssertEqual(a.turns, 3)
        XCTAssertEqual(a.webSearches, 1)
        XCTAssertEqual(a.webFetches, 1)
        XCTAssertEqual(a.xSearches, 2)
        XCTAssertEqual(a.trail, [
            "web_search: bun latest release",
            "x_keyword_search: from:bunjavascript release",
            "web_fetch: https://github.com/oven-sh/bun/releases",
            "x_thread_fetch: post 2096118228435251696",
        ])
        XCTAssertEqual(a.xPostLinks, [
            "https://x.com/bunjavascript/status/2096118228435251696",
            "https://twitter.com/bunjavascript/status/2096118228435251696",
        ])
    }

    func testStreamWithoutResultIsNoAnswer() {
        let partial = Self.stream.split(separator: "\n").dropLast().joined(separator: "\n")
        XCTAssertNil(AskGrokAnswer.parse(ndjson: partial))
        XCTAssertNil(AskGrokAnswer.parse(ndjson: ""))
    }

    func testErrorMessage() {
        let out = #"{"type":"error","message":"unknown effort level 'max'"}"#
        XCTAssertEqual(AskGrok.errorMessage(ndjson: out), "unknown effort level 'max'")
        XCTAssertNil(AskGrok.errorMessage(ndjson: Self.stream))
    }

    // MARK: - Run

    /// A stand-in `grok` that checks its argv, reports whether the
    /// Orchestrator variables leaked, echoes the prompt file and answers.
    private func fakeGrok() throws -> String {
        let path = (tmp as NSString).appendingPathComponent("grok")
        let script = #"""
        #!/bin/sh
        prompt=""; verbatim=no
        while [ $# -gt 0 ]; do
          case "$1" in
            --prompt-file) prompt="$2"; shift ;;
            --verbatim) verbatim=yes ;;
          esac
          shift
        done
        q=$(cat "$prompt" | tr -d '"\\')
        leak="${ORCHESTRATOR_SOCKET:-none}"
        echo '{"type":"assistant","message":{"content":[{"type":"server_tool_use","id":"w1","name":"web_search","input":{"query":"q"}}]}}'
        echo "{\"type\":\"result\",\"is_error\":false,\"result\":\"verbatim=$verbatim leak=$leak cwd=$(basename "$PWD") q=$q\",\"session_id\":\"01a0fce1-9038-7301-8a51-10bfad9438b3\",\"total_cost_usd\":0.01,\"duration_ms\":1200}"
        """#
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    func testRunAgainstFakeGrok() async throws {
        setenv("ORCHESTRATOR_SOCKET", "/should/not/leak.sock", 1)
        defer { unsetenv("ORCHESTRATOR_SOCKET") }
        let root = (tmp as NSString).appendingPathComponent("ask-grok")
        let out = try await AskGrok.execute(["question": AnyCodable("Is Bun 1.4.2 the latest?")],
                                            root: root, binary: try fakeGrok())
        let r = try XCTUnwrap(out.dict)
        XCTAssertEqual(r["answer"] as? String, "verbatim=yes leak=none cwd=workspace q=Is Bun 1.4.2 the latest?")
        XCTAssertEqual(r["grok_session_id"] as? String, "01a0fce1-9038-7301-8a51-10bfad9438b3")
        XCTAssertEqual(r["web_searches"] as? Int, 1)
        XCTAssertEqual(r["effort"] as? String, "medium")
        XCTAssertEqual(r["duration_seconds"] as? Double, 1.2)
        let runDir = try XCTUnwrap(r["run_dir"] as? String)
        XCTAssertEqual(try String(contentsOfFile: (runDir as NSString).appendingPathComponent("question.md"), encoding: .utf8),
                       "Is Bun 1.4.2 the latest?")
        XCTAssertTrue(FileManager.default.fileExists(atPath: (runDir as NSString).appendingPathComponent("stream.ndjson")))
    }

    func testRunWithoutAnswerReportsGrokError() async throws {
        let path = (tmp as NSString).appendingPathComponent("grok-fails")
        try "#!/bin/sh\necho '{\"type\":\"error\",\"message\":\"not signed in\"}'\nexit 1\n"
            .write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        do {
            _ = try await AskGrok.execute(["question": AnyCodable("q")],
                                          root: (tmp as NSString).appendingPathComponent("ask-grok"), binary: path)
            XCTFail("expected an error")
        } catch let e as CommandError {
            XCTAssertTrue(e.message.contains("grok exited 1 without an answer: not signed in"), e.message)
        }
    }

    func testPruneKeepsNewestRuns() throws {
        let runs = (tmp as NSString).appendingPathComponent("runs")
        for i in 0..<(AskGrok.keptRuns + 3) {
            try FileManager.default.createDirectory(atPath: (runs as NSString).appendingPathComponent(String(format: "20261002-%06d-aaaa", i)),
                                                    withIntermediateDirectories: true)
        }
        AskGrok.prune(runs: runs)
        let left = try FileManager.default.contentsOfDirectory(atPath: runs).sorted()
        XCTAssertEqual(left.count, AskGrok.keptRuns)
        XCTAssertEqual(left.first, "20261002-000003-aaaa")
    }

    // MARK: - Live

    func testLiveResearch() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ASK_GROK_LIVE"] == "1",
                          "set ASK_GROK_LIVE=1 to ask the real Grok (needs `grok login`; costs a few cents)")
        let out = try await AskGrok.execute([
            "question": AnyCodable("What is the latest stable release of Bun (the JavaScript runtime), when was it released, and what did the Bun team post about it on X? Cite the x.com post."),
            "effort": AnyCodable("low"),
        ], root: (tmp as NSString).appendingPathComponent("ask-grok"))
        let r = try XCTUnwrap(out.dict)
        XCTAssertFalse((r["answer"] as? String ?? "").isEmpty)
        XCTAssertGreaterThan(r["x_searches"] as? Int ?? 0, 0, "Grok should search X")
        XCTAssertGreaterThan(r["web_searches"] as? Int ?? 0, 0, "Grok should search the web")
        XCTAssertFalse((r["x_posts_cited"] as? [String] ?? []).isEmpty, "the answer should link an x.com post")
    }

    private func value(after flag: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
}
