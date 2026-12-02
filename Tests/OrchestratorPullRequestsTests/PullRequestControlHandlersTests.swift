import XCTest
import OrchestratorCore
import OrchestratorShared
@testable import OrchestratorPullRequests

/// The MCP surface over a real store (temp database) with a fake reviewer
/// session id — no git, no terminal, no `gh`.
@MainActor
final class PullRequestControlHandlersTests: XCTestCase {
    private var dir: URL!
    private var store: PullRequestStore!
    private var handlers: PullRequestCommandHandlers!
    private let projectID = UUID()
    private let sessionID = UUID()
    private var review: ReviewRecord!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pr-handlers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let gh = GitHubCLI(runner: { _, _, _ in (1, Data(), "gh must not be called in this test") })
        store = PullRequestStore(databasePath: dir.appendingPathComponent("pull-requests.sqlite").path, gh: gh)
        review = PullRequestBriefTests.sampleReview(projectID: projectID, sessionID: sessionID)
        store.insertForTesting(review, detail: PullRequestBriefTests.sampleDetail())
        store.awaitingFirstPass.insert(review.id)
        handlers = PullRequestControlHandlers.make(store: store)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func ctx(_ sid: UUID? = nil) -> CommandContext {
        CommandContext(projectID: projectID, sessionID: sid ?? sessionID)
    }

    private func req(_ cmd: String, _ args: [String: Any] = [:]) -> Request {
        Request(cmd: cmd, args: args.mapValues(AnyCodable.init))
    }

    private func dict(_ v: AnyCodable?) throws -> [String: Any] {
        try XCTUnwrap(v?.value as? [String: Any])
    }

    func testInstructionsAreTheSharedTextPlusTheProjectsOwn() async throws {
        try store.instructions.setShared("Shared.")
        try store.instructions.setProjectExtra(projectID, "Project only.")
        let out = try dict(await handlers.instructions(req("pr_review_instructions"), ctx()))
        let text = try XCTUnwrap(out["instructions"] as? String)
        XCTAssertTrue(text.hasPrefix("Shared."))
        XCTAssertTrue(text.hasSuffix("Project only."))
        XCTAssertTrue(store.instructions.directory.path.hasPrefix(dir.path), "beside the database, so tests stay in their temp dir")

        let other = try dict(await handlers.instructions(req("pr_review_instructions"), CommandContext(projectID: UUID(), sessionID: nil)))
        XCTAssertEqual(other["instructions"] as? String, "Shared.", "any terminal may read them; the extra is per project")
    }

    func testAddFindingLandsInTheStoreAsAReviewerFinding() async throws {
        let out = try dict(await handlers.addFinding(req("pr_add_finding", [
            "severity": "should_fix", "title": "Missing guard", "path": "src/a.swift", "line": 12,
            "body": "Guard the optional.", "evidence": "src/a.swift:12",
        ]), ctx()))
        let finding = try XCTUnwrap(out["finding"] as? [String: Any])
        XCTAssertEqual(finding["severity"] as? String, "should_fix")
        XCTAssertEqual(finding["title"] as? String, "Missing guard")
        XCTAssertEqual(finding["path"] as? String, "src/a.swift")
        XCTAssertEqual(finding["line"] as? Int, 12)
        XCTAssertEqual(finding["body"] as? String, "Guard the optional.")
        XCTAssertEqual(finding["evidence"] as? String, "src/a.swift:12")
        XCTAssertEqual(finding["origin"] as? String, "reviewer")
        XCTAssertEqual(finding["included"] as? Bool, true)

        let stored = store.findings(for: review)
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored[0].id, finding["id"] as? String)
        XCTAssertEqual(stored[0].origin, .reviewer)

        // Persisted: a fresh store over the same file sees it.
        let again = PullRequestStore(databasePath: store.databasePath, gh: GitHubCLI(runner: { _, _, _ in (1, Data(), "") }))
        XCTAssertEqual(again.findings(for: review).map(\.title), ["Missing guard"])
    }

    func testOriginBecomesDiscussionAfterTheVerdictReport() async throws {
        store.handleReport(from: sessionID, content: "VERDICT: comment\nMostly fine.")
        let updated = try XCTUnwrap(store.review(id: review.id))
        XCTAssertEqual(updated.suggestedVerdict, .comment)
        XCTAssertEqual(updated.summary, "", "the report's note is not the summary comment")
        let finished = try XCTUnwrap(updated.firstPassFinishedAt)
        XCTAssertEqual(finished.timeIntervalSinceNow, 0, accuracy: 5)
        // Persisted with the report.
        let again = PullRequestStore(databasePath: store.databasePath, gh: GitHubCLI(runner: { _, _, _ in (1, Data(), "") }))
        XCTAssertEqual(again.review(id: review.id)?.firstPassFinishedAt?.timeIntervalSince1970 ?? 0, finished.timeIntervalSince1970, accuracy: 0.001)
        let out = try dict(await handlers.addFinding(req("pr_add_finding", ["severity": "nit", "title": "Later", "body": "From the discussion."]), ctx()))
        XCTAssertEqual((out["finding"] as? [String: Any])?["origin"] as? String, "discussion")
    }

    func testDiscardDropsTheFindingsWithTheDraft() async throws {
        _ = try await handlers.addFinding(req("pr_add_finding", ["severity": "nit", "title": "A", "body": "a"]), ctx())
        _ = try await handlers.addFinding(req("pr_add_finding", ["severity": "blocking", "title": "B", "body": "b"]), ctx())
        XCTAssertEqual(store.findings(for: review).count, 2)
        // No terminals configured: the git step is skipped, the record is marked.
        try await store.discardReview(review: review)
        let discarded = try XCTUnwrap(store.review(id: review.id))
        XCTAssertEqual(discarded.status, .discarded)
        XCTAssertEqual(store.findings(for: review), [])
        let again = PullRequestStore(databasePath: store.databasePath, gh: GitHubCLI(runner: { _, _, _ in (1, Data(), "") }))
        XCTAssertEqual(again.findings(for: review), [], "gone from the database too")
        XCTAssertEqual(again.review(id: review.id)?.status, .discarded, "the record itself stays as history")
    }

    func testDiscardAfterPostKeepsTheFindings() async throws {
        _ = try await handlers.addFinding(req("pr_add_finding", ["severity": "nit", "title": "A", "body": "a"]), ctx())
        var posted = review!
        posted.status = .posted
        store.insertForTesting(posted)
        try await store.discardReview(review: posted)
        XCTAssertEqual(store.review(id: review.id)?.status, .posted)
        XCTAssertEqual(store.findings(for: review).map(\.title), ["A"], "what went out stays on record")
    }

    func testContextNamesThePinnedBase() async throws {
        var pinned = review!
        pinned.baseSHA = "ba5e"
        store.insertForTesting(pinned)
        let context = try dict(await handlers.context(req("pr_context"), ctx()))
        XCTAssertEqual(context["base_sha"] as? String, "ba5e")
    }

    func testListAndContext() async throws {
        _ = try await handlers.addFinding(req("pr_add_finding", ["severity": "blocking", "title": "A", "body": "a"]), ctx())
        let list = try dict(await handlers.listFindings(req("pr_list_findings"), ctx()))
        XCTAssertEqual((list["findings"] as? [[String: Any]])?.count, 1)

        let context = try dict(await handlers.context(req("pr_context"), ctx()))
        XCTAssertEqual(context["number"] as? Int, 198)
        XCTAssertEqual(context["title"] as? String, "feat: vouchers")
        XCTAssertEqual(context["author"] as? String, "octocat")
        XCTAssertEqual(context["base"] as? String, "main")
        XCTAssertEqual(context["head_sha"] as? String, review.headSHA)
        XCTAssertNil(context["base_sha"], "absent on a review without a pin")
        XCTAssertEqual(context["worktree_path"] as? String, "/tmp/r-worktrees/pr-198")
        XCTAssertEqual(context["body"] as? String, "## Summary\nDoes things.")
        XCTAssertEqual((context["checks"] as? [[String: Any]])?.map { $0["status"] as? String }, ["success", "failure"])
        XCTAssertEqual((context["files"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual((context["findings"] as? [[String: Any]])?.count, 1)
    }

    func testUpdateNeverTouchesOperatorFields() async throws {
        let added = try dict(await handlers.addFinding(req("pr_add_finding", ["severity": "nit", "title": "T", "path": "src/a.swift", "line": 3, "body": "B"]), ctx()))
        let id = try XCTUnwrap((added["finding"] as? [String: Any])?["id"] as? String)
        // The operator edits and unticks.
        _ = try store.updateFinding(id: id, editedBody: .some("operator words"), included: false)

        let out = try dict(await handlers.updateFinding(req("pr_update_finding", [
            "id": id, "severity": "blocking", "title": "T2", "line": 8, "body": "B2", "evidence": "e",
        ]), ctx()))
        let f = try XCTUnwrap(store.finding(id: id))
        XCTAssertEqual(f.severity, .blocking)
        XCTAssertEqual(f.title, "T2")
        XCTAssertEqual(f.path, "src/a.swift")
        XCTAssertEqual(f.line, 8)
        XCTAssertEqual(f.body, "B2")
        XCTAssertEqual(f.evidence, "e")
        XCTAssertEqual(f.editedBody, "operator words")
        XCTAssertFalse(f.included)
        XCTAssertEqual((out["finding"] as? [String: Any])?["included"] as? Bool, false)

        // An 8-char prefix (as the messages quote) resolves too.
        _ = try await handlers.updateFinding(req("pr_update_finding", ["id": String(id.prefix(8)), "title": "T3"]), ctx())
        XCTAssertEqual(store.finding(id: id)?.title, "T3")
    }

    func testDeleteFinding() async throws {
        let added = try dict(await handlers.addFinding(req("pr_add_finding", ["severity": "nit", "title": "T", "body": "B"]), ctx()))
        let id = try XCTUnwrap((added["finding"] as? [String: Any])?["id"] as? String)
        let out = try dict(await handlers.deleteFinding(req("pr_delete_finding", ["id": id]), ctx()))
        XCTAssertEqual(out["ok"] as? Bool, true)
        XCTAssertTrue(store.findings(for: review).isEmpty)
        await assertCommandError(try await handlers.deleteFinding(req("pr_delete_finding", ["id": id]), ctx()), contains: "no finding")
    }

    func testValidation() async throws {
        await assertCommandError(try await handlers.addFinding(req("pr_add_finding", ["severity": "huge", "title": "T", "body": "B"]), ctx()), contains: "severity must be")
        await assertCommandError(try await handlers.addFinding(req("pr_add_finding", ["severity": "nit", "title": " ", "body": "B"]), ctx()), contains: "title required")
        await assertCommandError(try await handlers.addFinding(req("pr_add_finding", ["severity": "nit", "title": "T", "body": ""]), ctx()), contains: "body required")
        await assertCommandError(try await handlers.addFinding(req("pr_add_finding", ["severity": "nit", "title": "T", "body": "B", "line": 4]), ctx()), contains: "line needs a path")
        await assertCommandError(try await handlers.updateFinding(req("pr_update_finding", ["title": "T"]), ctx()), contains: "id required")
    }

    func testNonReviewerSessionsAreRefused() async throws {
        let stranger = UUID()
        await assertCommandError(try await handlers.listFindings(req("pr_list_findings"), ctx(stranger)), contains: "no pull-request review for this session")
        await assertCommandError(try await handlers.addFinding(req("pr_add_finding", ["severity": "nit", "title": "T", "body": "B"]), CommandContext(projectID: projectID, sessionID: nil)), contains: "session_id required")
        // Same session, other project: refused too.
        await assertCommandError(try await handlers.listFindings(req("pr_list_findings"), CommandContext(projectID: UUID(), sessionID: sessionID)), contains: "no pull-request review")
        // A posted review no longer takes findings.
        var posted = review!
        posted.status = .posted
        store.insertForTesting(posted)
        await assertCommandError(try await handlers.addFinding(req("pr_add_finding", ["severity": "nit", "title": "T", "body": "B"]), ctx()), contains: "posted")
    }

    func testStoreFindingAPI() throws {
        let f = try store.addFinding(review: review, severity: .nit, title: "T", path: "/./src/x.swift", line: 0, body: "B", evidence: "  ", origin: .byOperator)
        XCTAssertEqual(f.path, "src/x.swift")
        XCTAssertNil(f.line)
        XCTAssertNil(f.evidence)
        XCTAssertEqual(f.origin, .byOperator)
        let updated = try store.updateFinding(id: f.id, path: .some(nil), line: .some(5))
        XCTAssertNil(updated.path)
        XCTAssertNil(updated.line, "a line without a path is dropped")
        // A path with `..` is dropped to "about the PR" rather than escaping the worktree.
        let escaped = try store.addFinding(review: review, severity: .nit, title: "T", path: "../etc/passwd", line: 3, body: "B", evidence: nil, origin: .byOperator)
        XCTAssertNil(escaped.path)
        XCTAssertNil(escaped.line)
        XCTAssertThrowsError(try store.deleteFinding(id: "nope"))
        store.setVerdict(review: review, verdict: .approve)
        store.setEditedSummary(review: review, text: "  ")
        XCTAssertEqual(store.review(id: review.id)?.verdict, .approve)
        XCTAssertNil(store.review(id: review.id)?.editedSummary)
        store.setEditedSummary(review: review, text: "mine")
        XCTAssertEqual(store.review(id: review.id)?.postedSummary, "mine")
    }

    private func assertCommandError(_ body: @autoclosure () async throws -> AnyCodable?, contains needle: String, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await body()
            XCTFail("expected a CommandError containing '\(needle)'", file: file, line: line)
        } catch let e as CommandError {
            XCTAssertTrue(e.message.contains(needle), "got: \(e.message)", file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }
}
