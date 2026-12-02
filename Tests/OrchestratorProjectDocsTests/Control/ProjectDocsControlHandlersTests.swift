import XCTest
import OrchestratorCore
import OrchestratorShared
@testable import OrchestratorProjectDocs

/// Every `docs_*` command over a real docs checkout (`DocsCheckout.setUp` in a temp repo).
@MainActor
final class ProjectDocsControlHandlersTests: XCTestCase {
    var fixture: GitFixture!
    var handlers: DatabaseCommandHandlers!
    var owners: FeatureOwners!
    var docs: URL!
    var live: Set<UUID> = []
    let project = UUID()
    let caller = UUID()

    override func setUp() async throws {
        fixture = try GitFixture()
        AgentDocsFolders.useStorage(fixture.root.appendingPathComponent("ready-folders.json"))
        let settings = fixture.root.appendingPathComponent("settings", isDirectory: true)
        owners = FeatureOwners(directory: settings)
        live = [caller]
        let repo = fixture.repo.path
        let (project, caller) = (self.project, self.caller)
        handlers = ProjectDocsControlHandlers.make(
            hooks: ProjectDocsHandlerHooks(
                mainCheckout: { $0 == project ? repo : nil },
                sessionExists: { [unowned self] _, session in self.live.contains(session) },
                callerName: { $0 == caller ? "feature lead" : nil }),
            checkout: fixture.checkout, owners: owners, settingsDirectory: settings)
    }

    override func tearDown() async throws {
        AgentDocsFolders.useStorage(nil)
        fixture = nil
    }

    private func makeReady() async throws {
        docs = try await fixture.checkout.setUp(mainCheckout: fixture.repo)
    }

    private func call(_ cmd: String, _ args: [String: Any] = [:], session: UUID? = nil) async throws -> [String: Any] {
        var wire: [String: AnyCodable] = [:]
        for (key, value) in args { wire[key] = AnyCodable(value) }
        let result = try await handlers.handle(Request(cmd: cmd, args: wire),
                                               CommandContext(projectID: project, sessionID: session ?? caller))
        return try XCTUnwrap(result?.value as? [String: Any])
    }

    private func error(_ cmd: String, _ args: [String: Any] = [:]) async -> String {
        do {
            _ = try await call(cmd, args)
            XCTFail("\(cmd) should have been refused")
            return ""
        } catch let error as CommandError {
            return error.message
        } catch {
            XCTFail("\(cmd): unexpected \(error)")
            return ""
        }
    }

    private func write(_ path: String, _ text: String) throws {
        let file = docs.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    // MARK: Not ready

    func testEveryToolButInfoIsRefusedUntilTheDocsAreReady() async throws {
        let info = try await call("docs_info")
        XCTAssertEqual(info["state"] as? String, "not_set_up")
        XCTAssertNil(info["path"])
        XCTAssertNil(AgentDocsFolders.path(projectID: project))

        for cmd in ProjectDocsControlHandlers.commandNames.sorted() where cmd != "docs_info" {
            let message = await error(cmd, ["feature": "x", "query": "x", "slug": "x", "id": "x", "text": "x"])
            XCTAssertTrue(message.contains("not_set_up"), "\(cmd): \(message)")
        }
    }

    func testAProjectWithoutACheckoutIsRefused() async {
        do {
            _ = try await handlers.handle(Request(cmd: "docs_info"), CommandContext(projectID: UUID(), sessionID: caller))
            XCTFail("expected a refusal")
        } catch {}
    }

    // MARK: Info

    func testInfoGivesThePathsAndCachesTheFolderForLaunches() async throws {
        try await makeReady()
        let info = try await call("docs_info")
        XCTAssertEqual(info["state"] as? String, "ready")
        XCTAssertEqual(info["branch"] as? String, ProjectDocs.branch)
        let path = try XCTUnwrap(info["path"] as? String)
        XCTAssertEqual(URL(fileURLWithPath: path).resolvingSymlinksInPath().path, docs.resolvingSymlinksInPath().path)
        XCTAssertEqual(info["features_path"] as? String, path + "/features")
        XCTAssertEqual(info["knowledge_path"] as? String, path + "/knowledge")
        XCTAssertEqual(info["issues_path"] as? String, path + "/issues")
        XCTAssertEqual(info["profile_path"] as? String, path + "/project.md")
        XCTAssertEqual(AgentDocsFolders.path(projectID: project), path)
        XCTAssertEqual(AgentDocsFolders.launchFolder(projectID: project), path)
        if case .ready? = DocsStateCache.state(projectID: project) {} else { XCTFail("state not cached") }
    }

    // MARK: Features

    /// After a migration `docs_info` carries what the code still says about docs/, so an
    /// agent can clean it up; a project that was only set up has no such field.
    func testInfoListsWhatAMigrationLeftBehind() async throws {
        try await makeReady()
        let plain = try await call("docs_info")
        XCTAssertNil(plain["leftovers"])

        let migrated = try GitFixture()
        try migrated.makeLegacyDocs()
        try migrated.write("CLAUDE.md", "# Project\n\n@docs/knowledge/INDEX.md\n")
        try migrated.write("src/read.test.ts", "const a = readFileSync(new URL(\"../docs/features/x/design/shared.js\", import.meta.url));\n")
        try migrated.write("src/routes.ts", "/** Routes (docs/features/x/contract.md). */\n")
        try migrated.write(".claude/skills/supervisor/SKILL.md", "old\n")
        try migrated.write("scripts/check.sh", "node .claude/skills/supervisor/app/kb.mjs check\n")
        try migrated.commitCode("code")
        try await migrated.checkout.migrate(mainCheckout: migrated.repo)
        let repo = migrated.repo.path
        let other = ProjectDocsControlHandlers.make(
            hooks: ProjectDocsHandlerHooks(mainCheckout: { _ in repo }),
            checkout: migrated.checkout, owners: owners, settingsDirectory: migrated.root.appendingPathComponent("settings"))
        let result = try await other.handle(Request(cmd: "docs_info", args: [:]), CommandContext(projectID: UUID(), sessionID: caller))
        let info = try XCTUnwrap(result?.value as? [String: Any])
        XCTAssertEqual(info["state"] as? String, "ready")
        let left = try XCTUnwrap(info["leftovers"] as? [String: Any])
        XCTAssertEqual(left["legacy_folder"] as? String, "docs")
        XCTAssertEqual(left["scanned"] as? String, "the working tree")
        XCTAssertEqual(left["mention_files"] as? Int, 2)
        let readers = try XCTUnwrap(left["reads_file"] as? [[String: Any]])
        XCTAssertEqual(readers.map { $0["path"] as? String }, ["src/read.test.ts"])
        XCTAssertEqual(readers.first?["reads_file_lines"] as? [Int], [1])
        XCTAssertEqual((left["mentions"] as? [[String: Any]])?.map { $0["path"] as? String }, ["src/routes.ts"])
        XCTAssertEqual(left["claude_imports"] as? [String], ["CLAUDE.md"])
        XCTAssertEqual((left["supervisor_skill"] as? [String: Any])?["path"] as? String, ".claude/skills/supervisor")
        XCTAssertEqual((left["supervisor_skill_mentions"] as? [[String: Any]])?.map { $0["path"] as? String }, ["scripts/check.sh"])
    }

    func testCreateListAndClaimAFeature() async throws {
        try await makeReady()
        let created = try await call("docs_feature_create", ["feature": "bulk-export", "title": "Bulk export", "summary": "Export many rows."])
        XCTAssertTrue((created["written"] as? [String] ?? []).contains("feature.md"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: docs.appendingPathComponent("features/bulk-export/feature.md").path))

        let again = try await call("docs_feature_create", ["feature": "bulk-export"])
        XCTAssertEqual((again["written"] as? [String])?.count, 0)
        let invalid = await error("docs_feature_create", ["feature": "Bad Name"])
        XCTAssertTrue(invalid.contains("kebab-case"), invalid)

        var list = try await call("docs_feature_list")
        var row = try XCTUnwrap((list["features"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["id"] as? String, "bulk-export")
        XCTAssertEqual(row["title"] as? String, "Bulk export")
        XCTAssertNil(row["owner"])

        _ = try CommentStore(docs: docs).add(feature: "bulk-export", anchor: CommentAnchor(tab: "Decisions", label: "D1"), body: "Why CSV only?")
        let claim = try await call("docs_feature_claim", ["feature": "bulk-export"])
        XCTAssertEqual(claim["owner"] as? String, caller.uuidString)
        let open = try XCTUnwrap(claim["open_comments"] as? [[String: Any]])
        XCTAssertEqual(open.map { $0["id"] as? String }, ["c1"])
        XCTAssertEqual(open.first?["points_at"] as? String, "D1")
        XCTAssertEqual(owners.owner(feature: "bulk-export", project: project), caller)

        list = try await call("docs_feature_list")
        row = try XCTUnwrap((list["features"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["owner"] as? String, caller.uuidString)
        XCTAssertEqual(row["owned_by_you"] as? Bool, true)

        let missing = await error("docs_feature_claim", ["feature": "nope"])
        XCTAssertTrue(missing.contains("nope"), missing)
    }

    func testAnOwnerWhoseSessionIsGoneIsCleared() async throws {
        try await makeReady()
        _ = try await call("docs_feature_create", ["feature": "bulk-export"])
        _ = try await call("docs_feature_claim", ["feature": "bulk-export"])
        live = []
        let list = try await call("docs_feature_list")
        XCTAssertNil((list["features"] as? [[String: Any]])?.first?["owner"])
        XCTAssertNil(owners.owner(feature: "bulk-export", project: project))
    }

    // MARK: Knowledge base

    func testKnowledgeNewSearchShowAndCheck() async throws {
        try await makeReady()
        let created = try await call("docs_kb_new", ["slug": "deploy-rollout", "title": "Deploy rollout", "summary": "How a release reaches production.", "area": "Release"])
        let path = try XCTUnwrap(created["path"] as? String)
        XCTAssertTrue(path.hasSuffix("knowledge/deploy-rollout.md"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: docs.appendingPathComponent("knowledge/INDEX.md").path))

        let exists = await error("docs_kb_new", ["slug": "deploy-rollout", "title": "x", "summary": "x", "area": "x"])
        XCTAssertTrue(exists.contains("exists"), exists)
        let incomplete = await error("docs_kb_new", ["slug": "other", "title": "x", "area": "x"])
        XCTAssertTrue(incomplete.contains("summary"), incomplete)

        let search = try await call("docs_kb_search", ["query": "rollout"])
        let hit = try XCTUnwrap((search["hits"] as? [[String: Any]])?.first)
        XCTAssertEqual(hit["slug"] as? String, "deploy-rollout")
        XCTAssertEqual(hit["summary"] as? String, "How a release reaches production.")
        let nothing = try await call("docs_kb_search", ["query": "zzzunknownzzz"])
        XCTAssertEqual(nothing["count"] as? Int, 0)

        let shown = try await call("docs_kb_show", ["slug": "deploy-rollout"])
        XCTAssertEqual(shown["title"] as? String, "Deploy rollout")
        XCTAssertEqual(shown["area"] as? String, "release")
        XCTAssertTrue((shown["text"] as? String ?? "").contains("# Deploy rollout"))
        XCTAssertEqual(shown["path"] as? String, path)
        let unknown = await error("docs_kb_show", ["slug": "nope"])
        XCTAssertTrue(unknown.contains("nope"), unknown)

        var check = try await call("docs_check")
        XCTAssertEqual(check["clean"] as? Bool, true)
        try write("knowledge/deploy-rollout.md", "---\nsummary: How a release reaches production.\narea: release\n---\n# Deploy rollout\n\nSee [gone](gone.md).\n")
        check = try await call("docs_check")
        XCTAssertEqual(check["clean"] as? Bool, false)
        XCTAssertTrue((check["problems"] as? [String] ?? []).contains { $0.contains("gone.md") })
    }

    // MARK: Issues

    func testIssuesFilterLimitAndThread() async throws {
        try await makeReady()
        try write("issues/tasks.md", """
        # Issues

        | State | Task | Worker | Needs | Done when | Tags |
        |---|---|---|---|---|---|
        | To do | **csv-timeout** · CSV export times out (Major, API) | — | bulk-export T3 | Exports of 50k rows finish | `severity:major` `system:api` |
        | To do | **dark-chip** · Chip unreadable in dark mode (Minor, UI) | — | theming T1 | Contrast passes | `severity:minor` `system:ui` |
        | To do | **retry-note** · Retries are not logged (Note, API) | — | bulk-export T5 | A log line per retry | `severity:note` `system:api` |
        """)
        try write("issues/resolved-issues.md", """
        # Threads

        ## csv-timeout: CSV export times out

        **Task** bulk-export T3 · **Status** Open

        **Lead** (supervisor) · 2026-11-01 10:00

        Major · API · from bulk-export T3. The export runs in one request.
        """)

        let all = try await call("docs_issues")
        XCTAssertEqual(all["total"] as? Int, 3)
        XCTAssertEqual((all["issues"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["csv-timeout", "dark-chip", "retry-note"])

        let api = try await call("docs_issues", ["tags": "system:api"])
        XCTAssertEqual((api["issues"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["csv-timeout", "retry-note"])
        let majorAPI = try await call("docs_issues", ["tags": "system:api, severity:major"])
        XCTAssertEqual((majorAPI["issues"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["csv-timeout"])
        let text = try await call("docs_issues", ["q": "chip"])
        XCTAssertEqual((text["issues"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["dark-chip"])

        let limited = try await call("docs_issues", ["limit": 2])
        XCTAssertEqual((limited["issues"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(limited["total"] as? Int, 3)
        XCTAssertEqual(limited["truncated"] as? Bool, true)

        let archive = try await call("docs_issues", ["archive": true])
        XCTAssertEqual(archive["total"] as? Int, 0)

        let thread = try await call("docs_issue_thread", ["id": "csv-timeout"])
        XCTAssertEqual(thread["resolved"] as? Bool, false)
        XCTAssertTrue((thread["thread"] as? String ?? "").contains("one request"))
        XCTAssertEqual(thread["done_when"] as? String, "Exports of 50k rows finish")

        let rowOnly = try await call("docs_issue_thread", ["id": "dark-chip"])
        XCTAssertTrue(rowOnly["thread"] is NSNull)
        let unknown = await error("docs_issue_thread", ["id": "nope"])
        XCTAssertTrue(unknown.contains("nope"), unknown)
    }

    // MARK: Comments

    func testCommentsReplyAndResolve() async throws {
        try await makeReady()
        _ = try await call("docs_feature_create", ["feature": "bulk-export"])
        let store = CommentStore(docs: docs)
        _ = try store.add(feature: "bulk-export", anchor: CommentAnchor(tab: "Design", screen: "01-screen.html"), body: "Make the button primary.")
        _ = try store.add(feature: "bulk-export", body: "Second thought.")

        var listed = try await call("docs_comments", ["feature": "bulk-export"])
        XCTAssertEqual(listed["count"] as? Int, 2)
        XCTAssertEqual(listed["waiting_for_agent"] as? [String], ["c1", "c2"])

        let reply = try await call("docs_comment_reply", ["feature": "bulk-export", "id": "c1", "text": "Looking at it."])
        XCTAssertEqual(reply["status"] as? String, "open")
        XCTAssertEqual(reply["replies"] as? Int, 1)
        var first = try XCTUnwrap(try store.list(feature: "bulk-export").first)
        XCTAssertEqual(first.replies.last?.author, "feature lead")
        XCTAssertFalse(first.isWaitingForAgent)

        let resolved = try await call("docs_comment_reply", ["feature": "bulk-export", "id": "c1", "text": "Done: primary now.", "resolve": true])
        XCTAssertEqual(resolved["status"] as? String, "resolved")
        first = try XCTUnwrap(try store.list(feature: "bulk-export").first)
        XCTAssertEqual(first.status, .resolved)
        XCTAssertEqual(first.replies.count, 2)

        listed = try await call("docs_comments", ["feature": "bulk-export", "open_only": true])
        XCTAssertEqual((listed["comments"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["c2"])

        let unknown = await error("docs_comment_reply", ["feature": "bulk-export", "id": "c9", "text": "x"])
        XCTAssertTrue(unknown.contains("c9"), unknown)
        let empty = await error("docs_comment_reply", ["feature": "bulk-export", "id": "c2"])
        XCTAssertTrue(empty.contains("text"), empty)
    }

    func testPageShotDrawsAFeaturesDesignScreen() async throws {
        try await makeReady()
        _ = try await call("docs_feature_create", ["feature": "page-shots", "title": "Page shots"])

        let bad = await error("docs_page_shot", ["path": "features/page-shots/design/01-screen.html", "width": 100])
        XCTAssertTrue(bad.hasPrefix("docs_page_shot: `width` must be 320…2560"), bad)
        let outside = await error("docs_page_shot", ["path": "../README.md"])
        XCTAssertTrue(outside.hasPrefix("docs_page_shot: `path` must be a file inside the docs folder"), outside)
        let escaping = await error("docs_page_shot", ["path": "features/page-shots/feature.md", "output": NSHomeDirectory() + "/orc-shot.png"])
        XCTAssertTrue(escaping.contains("must be inside the docs folder"), escaping)
        let noPath = await error("docs_page_shot")
        XCTAssertEqual(noPath, "`path` is required")

        if ProcessInfo.processInfo.environment["ORC_SKIP_WEBKIT_TESTS"] != nil { return }
        let shot = try await call("docs_page_shot", ["path": "features/page-shots/design/01-screen.html", "width": 390, "theme": "dark"])
        let file = docs.appendingPathComponent("features/page-shots/shots/01-screen-390-dark.png").path
        XCTAssertEqual(shot["file"] as? String, file)
        XCTAssertEqual(shot["width"] as? Int, 390)
        XCTAssertEqual(shot["theme"] as? String, "dark")
        XCTAssertEqual(shot["cut"] as? Bool, false)
        XCTAssertNil(shot["note"])
        XCTAssertGreaterThanOrEqual(shot["height"] as? Int ?? 0, 844)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file))
        // The folder is git-ignored: the picture never reaches the branch.
        XCTAssertEqual(fixture.run(["check-ignore", "-q", "features/page-shots/shots/01-screen-390-dark.png"], in: docs).status, 0)
    }
}
