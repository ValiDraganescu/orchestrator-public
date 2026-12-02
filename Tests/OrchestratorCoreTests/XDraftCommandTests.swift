import Darwin
import Foundation
import XCTest
import OrchestratorShared
@testable import OrchestratorCore

/// The `x_*draft*` control commands over a real socket — the surface both
/// `orc mcp` (agents) and the native host (browser extension) use. Harness
/// shape follows `CompactTerminalCommandTests`; the store is a throwaway.
@MainActor
final class XDraftCommandTests: XCTestCase {
    private var projectDir: URL!
    private var store: TerminalStore!
    private var server: ControlServer!
    private var socketPaths: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        TestNamespaceIsolation.activate()
        projectDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orc-xdraft-cmd-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        store = TerminalStore()
        server = ControlServer(store: store, subagentStore: SubagentStore(), runConfigStore: RunConfigStore(), broker: Broker())
        server.xDraftStore = XDraftStore(
            database: try XDraftDatabase(at: projectDir.appendingPathComponent("xdrafts.sqlite")),
            library: XDraftLibrary(root: projectDir.appendingPathComponent("library")))
    }

    override func tearDown() async throws {
        for path in socketPaths { unlink(path) }
        socketPaths = []
        if let projectDir { try? FileManager.default.removeItem(at: projectDir) }
        projectDir = nil
        server = nil
        store = nil
        try await super.tearDown()
    }

    private func makeRoot() -> RootProject {
        let root = RootProject(id: UUID(), cwd: projectDir.path)
        store.roots.append(root)
        socketPaths.append(root.controlSocketPath)
        server.start()
        return root
    }

    private func writer(in root: RootProject) -> TerminalSession {
        let s = TerminalSession(projectID: root.id, projectSocketPath: root.controlSocketPath,
                                initialCwd: projectDir.path, customTitle: "launch-writer", kind: .claude)
        root.children.append(s)
        return s
    }

    private func call(_ root: RootProject, _ cmd: String, _ args: [String: Any]) async throws -> [String: Any] {
        let resp = try await roundTrip(socketPath: root.controlSocketPath,
                                       request: Request(cmd: cmd, args: args.mapValues { AnyCodable($0) }))
        guard resp.ok else { throw CommandError(resp.error ?? "failed") }
        return resp.result?.value as? [String: Any] ?? [:]
    }

    private func callError(_ root: RootProject, _ cmd: String, _ args: [String: Any]) async throws -> String? {
        let resp = try await roundTrip(socketPath: root.controlSocketPath,
                                       request: Request(cmd: cmd, args: args.mapValues { AnyCodable($0) }))
        return resp.ok ? nil : resp.error
    }

    // MARK: - Agent surface

    func testCreateRecordsAgentAndResolvesRelativeMedia() async throws {
        let root = makeRoot()
        let agent = writer(in: root)
        let media = projectDir.appendingPathComponent("docs/tree.png")
        try FileManager.default.createDirectory(at: media.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 100).write(to: media)

        let created = try await call(root, "x_create_draft", [
            "from_session_id": agent.id.uuidString,
            "kind": "thread",
            "title": "Agent tree thread",
            "posts": [
                ["text": "I got tired of juggling sessions", "media": ["docs/tree.png"]],
                ["text": "Children inherit the parent's directory."],
            ],
        ])
        let draft = try XCTUnwrap(created["draft"] as? [String: Any])
        let id = try XCTUnwrap(draft["id"] as? String)
        XCTAssertEqual(draft["status"] as? String, "draft")
        XCTAssertEqual(draft["post_count"] as? Int, 2)
        let by = try XCTUnwrap(draft["created_by"] as? [String: Any])
        XCTAssertEqual(by["agent"] as? String, "launch-writer")
        XCTAssertEqual(by["address"] as? String, ControlServer.managerAddress(title: "launch-writer", sessionID: agent.id))
        XCTAssertNotNil(by["created_at"] ?? draft["created_at"])

        let list = try await call(root, "x_list_drafts", [:])
        XCTAssertEqual((list["drafts"] as? [[String: Any]])?.map { $0["id"] as? String }, [id])
        XCTAssertNil((list["drafts"] as? [[String: Any]])?.first?["posts"], "list is summaries unless include_posts")

        let got = try await call(root, "x_get_draft", ["id": id])
        let posts = try XCTUnwrap((got["draft"] as? [String: Any])?["posts"] as? [[String: Any]])
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual((posts[0]["media"] as? [[String: Any]])?.first?["name"] as? String, "tree.png")
    }

    func testValidationErrorListsProblems() async throws {
        let root = makeRoot()
        let err = try await callError(root, "x_create_draft", [
            "posts": [["text": String(repeating: "x", count: 300), "media": ["nope.png"]]],
        ])
        let message = try XCTUnwrap(err)
        XCTAssertTrue(message.contains("300 characters"), message)
        XCTAssertTrue(message.contains("file not found"), message)
    }

    func testUpdateAndDelete() async throws {
        let root = makeRoot()
        let id = try await createSimple(root, posts: ["one"])
        let updated = try await call(root, "x_update_draft", ["id": id, "posts": ["one", "two"], "kind": "thread", "max_chars": 4000])
        let d = try XCTUnwrap(updated["draft"] as? [String: Any])
        XCTAssertEqual(d["post_count"] as? Int, 2)
        XCTAssertEqual(d["max_chars"] as? Int, 4000)
        _ = try await call(root, "x_delete_draft", ["id": id])
        let err = try await callError(root, "x_get_draft", ["id": id])
        XCTAssertNotNil(err)
    }

    // MARK: - Extension surface

    func testMarkPostedFindByTweetAndProgress() async throws {
        let root = makeRoot()
        let id = try await createSimple(root, posts: ["a", "b", "c"])

        var r = try await call(root, "x_draft_mark_posted", ["id": id, "index": 0, "tweet_id": "1850000000000000001",
                                                             "url": "https://x.com/me/status/1850000000000000001"])
        var d = try XCTUnwrap(r["draft"] as? [String: Any])
        XCTAssertEqual(d["status"] as? String, "posting")
        XCTAssertEqual(d["progress"] as? String, "1 of 3 posted")
        XCTAssertEqual(d["next_index"] as? Int, 1)
        XCTAssertEqual(d["last_posted_url"] as? String, "https://x.com/me/status/1850000000000000001")

        r = try await call(root, "x_draft_find_by_tweet", ["tweet_id": "1850000000000000001"])
        XCTAssertEqual(r["found"] as? Bool, true)
        XCTAssertEqual(r["index"] as? Int, 0)
        r = try await call(root, "x_draft_find_by_tweet", ["tweet_id": "42"])
        XCTAssertEqual(r["found"] as? Bool, false)

        _ = try await call(root, "x_draft_mark_posted", ["id": id, "index": 1, "tweet_id": "2"])
        r = try await call(root, "x_draft_mark_posted", ["id": id, "index": 2, "tweet_id": "3"])
        d = try XCTUnwrap(r["draft"] as? [String: Any])
        XCTAssertEqual(d["status"] as? String, "posted")
        XCTAssertEqual((d["posted"] as? [[String: Any]])?.count, 3)

        let err = try await callError(root, "x_update_draft", ["id": id, "posts": ["changed"]])
        XCTAssertNotNil(err, "posts are frozen once posting started")
    }

    func testMediaChunksStayUnderTheNativeMessagingCap() async throws {
        let root = makeRoot()
        let video = projectDir.appendingPathComponent("clip.mp4")
        let bytes = Data((0..<1_200_000).map { UInt8($0 % 253) })
        try bytes.write(to: video)
        let created = try await call(root, "x_create_draft", ["posts": [["text": "watch", "media": [video.path]]]])
        let draft = try XCTUnwrap(created["draft"] as? [String: Any])
        let id = try XCTUnwrap(draft["id"] as? String)
        let mediaID = try XCTUnwrap(((draft["posts"] as? [[String: Any]])?.first?["media"] as? [[String: Any]])?.first?["id"] as? String)

        var assembled = Data()
        var offset = 0
        var done = false
        while !done {
            let r = try await call(root, "x_draft_media_chunk", ["id": id, "media_id": mediaID, "offset": offset])
            let encoded = try JSONSerialization.data(withJSONObject: ["result": r])
            XCTAssertLessThan(encoded.count, 1_048_576, "a native-messaging reply must stay under 1 MB")
            XCTAssertEqual(r["mime"] as? String, "video/mp4")
            XCTAssertEqual(r["total"] as? Int, bytes.count)
            assembled.append(try XCTUnwrap(Data(base64Encoded: r["data_b64"] as? String ?? "")))
            offset += r["length"] as? Int ?? 0
            done = r["done"] as? Bool ?? true
        }
        XCTAssertEqual(assembled, bytes)
    }

    // MARK: - Articles

    func testArticleCreateCountsWarningsAndContent() async throws {
        let root = makeRoot()
        let agent = writer(in: root)
        let folder = projectDir.appendingPathComponent("docs/articles")
        try XArticleDraftTests.png(folder.appendingPathComponent("post/chart.png"), width: 160, height: 90)
        let header = try XArticleDraftTests.png(folder.appendingPathComponent("post/thumb.png"), width: 1000, height: 400)
        try """
        # The Title

        Run `make` first, with **care**.

        ![The chart](post/chart.png)

        | a | b |
        |---|---|
        | 1 | 2 |
        """.write(to: folder.appendingPathComponent("post.md"), atomically: true, encoding: .utf8)

        let created = try await call(root, "x_create_article_draft", [
            "from_session_id": agent.id.uuidString,
            "markdown_path": "docs/articles/post.md",
            "header_image": header.path,
        ])
        let counts = try XCTUnwrap(created["counts"] as? [String: Any])
        XCTAssertEqual(counts["blocks"] as? Int, 3)
        XCTAssertEqual(counts["markdown_entities"] as? Int, 1)
        XCTAssertEqual(counts["image_markers"] as? Int, 1)
        XCTAssertTrue((created["warnings"] as? [String] ?? []).contains { $0.contains("`make`") })

        let draft = try XCTUnwrap(created["draft"] as? [String: Any])
        let id = try XCTUnwrap(draft["id"] as? String)
        XCTAssertEqual(draft["kind"] as? String, "article")
        XCTAssertEqual(draft["title"] as? String, "The Title")
        XCTAssertEqual(draft["preview"] as? String, "Run make first, with care.")
        XCTAssertNil(draft["max_chars"])
        let article = try XCTUnwrap(draft["article"] as? [String: Any])
        XCTAssertEqual((article["images"] as? [[String: Any]])?.first?["marker"] as? String, "[IMAGE: chart]")
        XCTAssertNotNil(article["header"])
        XCTAssertNil(article["content"], "content only on request")

        let full = try await call(root, "x_get_draft", ["id": id, "include_content": true])
        let content = try XCTUnwrap(((full["draft"] as? [String: Any])?["article"] as? [String: Any])?["content"] as? [String: Any])
        XCTAssertEqual((content["blocks"] as? [[String: Any]])?.map { $0["type"] as? String }, ["unstyled", "unstyled", "atomic"])
        XCTAssertEqual(((content["entity_map"] as? [[String: Any]])?.first?["value"] as? [String: Any])?["type"] as? String, "MARKDOWN")

        // A post's tools don't touch articles.
        let wrong = try await callError(root, "x_update_draft", ["id": id, "posts": ["x"]])
        XCTAssertTrue(wrong?.contains("x_update_article_draft") ?? false)
    }

    func testArticleValidationAndMarks() async throws {
        let root = makeRoot()
        let err = try await callError(root, "x_create_article_draft", ["markdown": "# T\n\n![gone](nope.png)\n\n```bash\nopen"])
        let message = try XCTUnwrap(err)
        XCTAssertTrue(message.contains("never closed"), message)
        XCTAssertTrue(message.contains("not found"), message)

        let created = try await call(root, "x_create_article_draft", ["markdown": "# T\n\nBody."])
        let id = try XCTUnwrap((created["draft"] as? [String: Any])?["id"] as? String)
        let edit = "https://x.com/compose/articles/edit/1975000000000000001"
        var r = try await call(root, "x_article_mark", ["id": id, "state": "loaded", "url": edit])
        var a = try XCTUnwrap((r["draft"] as? [String: Any])?["article"] as? [String: Any])
        XCTAssertEqual((r["draft"] as? [String: Any])?["status"] as? String, "loaded")
        XCTAssertEqual(a["edit_url"] as? String, edit)

        r = try await call(root, "x_article_mark", ["id": id, "state": "published", "url": "https://x.com/i/article/1975000000000000001"])
        a = try XCTUnwrap((r["draft"] as? [String: Any])?["article"] as? [String: Any])
        XCTAssertEqual((r["draft"] as? [String: Any])?["status"] as? String, "published")
        XCTAssertEqual(a["published_url"] as? String, "https://x.com/i/article/1975000000000000001")

        let list = try await call(root, "x_list_drafts", ["status": "published"])
        XCTAssertEqual((list["drafts"] as? [[String: Any]])?.map { $0["id"] as? String }, [id])
        let bad = try await callError(root, "x_article_mark", ["id": id, "state": "posted"])
        XCTAssertNotNil(bad)
    }

    // MARK: - Helpers

    private func createSimple(_ root: RootProject, posts: [String]) async throws -> String {
        let created = try await call(root, "x_create_draft", ["posts": posts])
        return try XCTUnwrap((created["draft"] as? [String: Any])?["id"] as? String)
    }

    private nonisolated func roundTrip(socketPath: String, request: Request) async throws -> Response {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Response, Error>) in
            DispatchQueue.global().async {
                do { cont.resume(returning: try Self.blockingRoundTrip(socketPath: socketPath, request: request)) }
                catch { cont.resume(throwing: error) }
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
        var chunk = [UInt8](repeating: 0, count: 65536)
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
