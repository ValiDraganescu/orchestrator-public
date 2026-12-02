import XCTest
@testable import OrchestratorPullRequests

final class PullRequestDatabaseTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pr-db-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testReviewAndFindingRoundTrip() throws {
        let url = dir.appendingPathComponent("pull-requests.sqlite")
        let db = try PullRequestDatabase(at: url)
        let sid = UUID()
        var review = ReviewRecord(
            projectID: UUID(), remote: GitHubRemote(host: "github.com", owner: "o", repo: "r"), number: 7,
            headSHA: "abc123", baseRef: "main", baseSHA: "ba5e000", worktreePath: "/tmp/wt", branch: "pr/7-abc123", sessionID: sid,
            engine: .grok, agent: "orc-pr-reviewer", model: "grok-4.7", effort: "high",
            suggestedVerdict: .comment, verdict: .approve, summary: "sum", editedSummary: "edited",
            status: .active, postedReviewID: nil, postedURL: nil, postedAt: nil, firstPassStartedAt: Date(timeIntervalSince1970: 1_500),
            createdAt: Date(timeIntervalSince1970: 1_000), updatedAt: Date(timeIntervalSince1970: 2_000)
        )
        try db.upsertReview(review)
        let f1 = Finding(reviewID: review.id, severity: .blocking, title: "t1", path: "a.swift", line: 3, body: "b1", editedBody: "e1", evidence: "a.swift:3", origin: .reviewer, included: true, createdAt: Date(timeIntervalSince1970: 10), updatedAt: Date(timeIntervalSince1970: 11))
        let f2 = Finding(reviewID: review.id, severity: .nit, title: "t2", body: "b2", origin: .byOperator, included: false, createdAt: Date(timeIntervalSince1970: 12), updatedAt: Date(timeIntervalSince1970: 12))
        try db.upsertFinding(f1)
        try db.upsertFinding(f2)

        // Reopen: everything comes back as written.
        let reopened = try PullRequestDatabase(at: url)
        let reviews = reopened.reviews()
        XCTAssertEqual(reviews.count, 1)
        let r = reviews[0]
        XCTAssertEqual(r.id, review.id)
        XCTAssertEqual(r.remote, review.remote)
        XCTAssertEqual(r.number, 7)
        XCTAssertEqual(r.headSHA, "abc123")
        XCTAssertEqual(r.baseRef, "main")
        XCTAssertEqual(r.baseSHA, "ba5e000")
        XCTAssertEqual(r.worktreePath, "/tmp/wt")
        XCTAssertEqual(r.branch, "pr/7-abc123")
        XCTAssertEqual(r.sessionID, sid)
        XCTAssertEqual(r.engine, .grok)
        XCTAssertEqual(r.agent, "orc-pr-reviewer")
        XCTAssertEqual(r.model, "grok-4.7")
        XCTAssertEqual(r.effort, "high")
        XCTAssertEqual(r.suggestedVerdict, .comment)
        XCTAssertEqual(r.verdict, .approve)
        XCTAssertEqual(r.summary, "sum")
        XCTAssertEqual(r.editedSummary, "edited")
        XCTAssertEqual(r.status, .active)
        XCTAssertNil(r.postedReviewID)
        XCTAssertEqual(r.firstPassStartedAt.timeIntervalSince1970, 1_500, accuracy: 0.001)
        XCTAssertEqual(r.createdAt.timeIntervalSince1970, 1_000, accuracy: 0.001)
        XCTAssertEqual(r.updatedAt.timeIntervalSince1970, 2_000, accuracy: 0.001)

        let findings = reopened.findings(reviewID: review.id)
        XCTAssertEqual(findings.map(\.id), [f1.id, f2.id])
        XCTAssertEqual(findings[0].severity, .blocking)
        XCTAssertEqual(findings[0].path, "a.swift")
        XCTAssertEqual(findings[0].line, 3)
        XCTAssertEqual(findings[0].editedBody, "e1")
        XCTAssertEqual(findings[0].evidence, "a.swift:3")
        XCTAssertEqual(findings[0].origin, .reviewer)
        XCTAssertTrue(findings[0].included)
        XCTAssertNil(findings[1].path)
        XCTAssertNil(findings[1].line)
        XCTAssertNil(findings[1].editedBody)
        XCTAssertEqual(findings[1].origin, .byOperator)
        XCTAssertFalse(findings[1].included)
        XCTAssertEqual(reopened.findings()[review.id]?.count, 2)

        // Upsert updates in place; posted fields round-trip.
        review.status = .posted
        review.postedReviewID = 99
        review.postedURL = "https://github.com/o/r/pull/7#pullrequestreview-99"
        review.postedAt = Date(timeIntervalSince1970: 3_000)
        try reopened.upsertReview(review)
        let posted = reopened.reviews()[0]
        XCTAssertEqual(posted.status, .posted)
        XCTAssertEqual(posted.postedReviewID, 99)
        XCTAssertEqual(posted.postedAt?.timeIntervalSince1970 ?? 0, 3_000, accuracy: 0.001)

        // Delete finding, then cascade on review delete.
        try reopened.deleteFinding(id: f2.id)
        XCTAssertEqual(reopened.findings(reviewID: review.id).count, 1)
        try reopened.deleteReview(id: review.id)
        XCTAssertEqual(reopened.reviews().count, 0)
        XCTAssertEqual(reopened.findings(reviewID: review.id).count, 0)
    }

    func testReviewsNewestFirst() throws {
        let db = try PullRequestDatabase(at: dir.appendingPathComponent("x.sqlite"))
        let older = ReviewRecord(projectID: UUID(), remote: GitHubRemote(owner: "o", repo: "r"), number: 1, headSHA: "a", baseRef: "main", createdAt: Date(timeIntervalSince1970: 1))
        let newer = ReviewRecord(projectID: UUID(), remote: GitHubRemote(owner: "o", repo: "r"), number: 2, headSHA: "b", baseRef: "main", createdAt: Date(timeIntervalSince1970: 2))
        try db.upsertReview(older)
        try db.upsertReview(newer)
        XCTAssertEqual(db.reviews().map(\.number), [2, 1])
    }

    func testFirstPassFinishedAtRoundTrips() throws {
        let url = dir.appendingPathComponent("fp.sqlite")
        let db = try PullRequestDatabase(at: url)
        var review = ReviewRecord(projectID: UUID(), remote: GitHubRemote(owner: "o", repo: "r"), number: 3, headSHA: "a", baseRef: "main")
        try db.upsertReview(review)
        XCTAssertNil(try PullRequestDatabase(at: url).reviews()[0].firstPassFinishedAt)
        review.firstPassFinishedAt = Date(timeIntervalSince1970: 4_000)
        try db.upsertReview(review)
        XCTAssertEqual(try PullRequestDatabase(at: url).reviews()[0].firstPassFinishedAt?.timeIntervalSince1970 ?? 0, 4_000, accuracy: 0.001)
        review.firstPassFinishedAt = nil
        try db.upsertReview(review)
        XCTAssertNil(try PullRequestDatabase(at: url).reviews()[0].firstPassFinishedAt, "re-run clears it")
    }

    /// Rewind a current file to an older schema with the sqlite3 CLI.
    private func rewind(_ url: URL, sql: String) throws {
        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = [url.path, sql]
        try sqlite.run()
        sqlite.waitUntilExit()
        guard sqlite.terminationStatus == 0 else { throw XCTSkip("sqlite3 CLI unavailable or too old for DROP COLUMN") }
    }

    func testMigratesV1ToV4WithABackup() throws {
        let url = dir.appendingPathComponent("v1.sqlite")
        let review = ReviewRecord(projectID: UUID(), remote: GitHubRemote(owner: "o", repo: "r"), number: 5, headSHA: "a", baseRef: "main", summary: "kept")
        do {
            let db = try PullRequestDatabase(at: url)
            try db.upsertReview(review)
        }
        // The v1 shape: neither first_pass_finished_at (v2) nor base_sha (v3).
        try rewind(url, sql: "ALTER TABLE reviews DROP COLUMN first_pass_finished_at; ALTER TABLE reviews DROP COLUMN base_sha; ALTER TABLE reviews DROP COLUMN first_pass_started_at; UPDATE schema_meta SET version = 1;")

        let migrated = try PullRequestDatabase(at: url)
        let rows = migrated.reviews()
        XCTAssertEqual(rows.map(\.summary), ["kept"])
        XCTAssertNil(rows[0].firstPassFinishedAt)
        XCTAssertNil(rows[0].baseSHA)
        var done = rows[0]
        done.firstPassFinishedAt = Date(timeIntervalSince1970: 7)
        done.baseSHA = "ba5e"
        try migrated.upsertReview(done)
        XCTAssertEqual(migrated.reviews()[0].firstPassFinishedAt?.timeIntervalSince1970 ?? 0, 7, accuracy: 0.001)
        XCTAssertEqual(migrated.reviews()[0].baseSHA, "ba5e")
        XCTAssertEqual(migrated.reviews()[0].firstPassStartedAt.timeIntervalSince1970, rows[0].createdAt.timeIntervalSince1970, accuracy: 0.001, "an old row's clock defaults to its creation")
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("pre-migrate-v1-to-v4") }
        XCTAssertFalse(backups.isEmpty, "the pre-migration copy (plus its WAL/SHM sidecars) is kept")
    }

    func testMigratesV2ToV4KeepingTheFirstPassClock() throws {
        let url = dir.appendingPathComponent("v2.sqlite")
        let review = ReviewRecord(projectID: UUID(), remote: GitHubRemote(owner: "o", repo: "r"), number: 5, headSHA: "a", baseRef: "main", summary: "kept", firstPassFinishedAt: Date(timeIntervalSince1970: 9))
        do {
            let db = try PullRequestDatabase(at: url)
            try db.upsertReview(review)
        }
        try rewind(url, sql: "ALTER TABLE reviews DROP COLUMN base_sha; ALTER TABLE reviews DROP COLUMN first_pass_started_at; UPDATE schema_meta SET version = 2;")

        let migrated = try PullRequestDatabase(at: url)
        let rows = migrated.reviews()
        XCTAssertEqual(rows.map(\.summary), ["kept"])
        XCTAssertEqual(rows[0].firstPassFinishedAt?.timeIntervalSince1970 ?? 0, 9, accuracy: 0.001)
        XCTAssertNil(rows[0].baseSHA, "a pre-v3 review diffs against the live merge-base")
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("pre-migrate-v2-to-v4") }
        XCTAssertFalse(backups.isEmpty)
    }

    func testMigratesV3ToV4DefaultingTheStartToCreation() throws {
        let url = dir.appendingPathComponent("v3.sqlite")
        let review = ReviewRecord(projectID: UUID(), remote: GitHubRemote(owner: "o", repo: "r"), number: 5, headSHA: "a", baseRef: "main", baseSHA: "b", summary: "kept", createdAt: Date(timeIntervalSince1970: 4_000))
        do {
            let db = try PullRequestDatabase(at: url)
            try db.upsertReview(review)
        }
        try rewind(url, sql: "ALTER TABLE reviews DROP COLUMN first_pass_started_at; UPDATE schema_meta SET version = 3;")
        let migrated = try PullRequestDatabase(at: url)
        let rows = migrated.reviews()
        XCTAssertEqual(rows.map(\.baseSHA), ["b"])
        XCTAssertEqual(rows[0].firstPassStartedAt.timeIntervalSince1970, 4_000, accuracy: 0.001)
        var later = rows[0]
        later.firstPassStartedAt = Date(timeIntervalSince1970: 5_000)
        try migrated.upsertReview(later)
        XCTAssertEqual(migrated.reviews()[0].firstPassStartedAt.timeIntervalSince1970, 5_000, accuracy: 0.001)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("pre-migrate-v3-to-v4") }.isEmpty)
    }

    func testDeleteFindingsOfOneReview() throws {
        let db = try PullRequestDatabase(at: dir.appendingPathComponent("f.sqlite"))
        let a = ReviewRecord(projectID: UUID(), remote: GitHubRemote(owner: "o", repo: "r"), number: 1, headSHA: "a", baseRef: "main")
        let b = ReviewRecord(projectID: UUID(), remote: GitHubRemote(owner: "o", repo: "r"), number: 2, headSHA: "b", baseRef: "main")
        try db.upsertReview(a)
        try db.upsertReview(b)
        try db.upsertFinding(Finding(reviewID: a.id, severity: .nit, title: "ta", body: "b", origin: .reviewer))
        try db.upsertFinding(Finding(reviewID: b.id, severity: .nit, title: "tb", body: "b", origin: .reviewer))
        try db.deleteFindings(reviewID: a.id)
        XCTAssertEqual(db.findings(reviewID: a.id), [])
        XCTAssertEqual(db.findings(reviewID: b.id).map(\.title), ["tb"])
        XCTAssertEqual(db.reviews().count, 2, "the review rows stay")
    }

    func testFromFutureSchemaIsRefusedWithBackup() throws {
        let url = dir.appendingPathComponent("future.sqlite")
        _ = try PullRequestDatabase(at: url)
        // Bump the version by hand.
        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = [url.path, "UPDATE schema_meta SET version = 99;"]
        try sqlite.run()
        sqlite.waitUntilExit()
        guard sqlite.terminationStatus == 0 else { throw XCTSkip("sqlite3 CLI unavailable") }
        XCTAssertThrowsError(try PullRequestDatabase(at: url)) { error in
            guard case PullRequestDatabaseError.fromFutureSchema(let v, let backup) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(v, 99)
            XCTAssertNotNil(backup)
        }
    }
}
