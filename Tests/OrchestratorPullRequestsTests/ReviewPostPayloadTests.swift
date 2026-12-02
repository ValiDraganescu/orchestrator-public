import XCTest
@testable import OrchestratorPullRequests

final class ReviewPostPayloadTests: XCTestCase {
    func testThreeIncludedFindingsTwoAnchoredOneOutside() {
        var review = PullRequestBriefTests.sampleReview()
        review.suggestedVerdict = .requestChanges
        review.summary = "reviewer summary"
        review.editedSummary = "Operator's summary."
        let anchoredA = Finding(reviewID: review.id, severity: .blocking, title: "Null deref", path: "src/a.swift", line: 12, body: "reviewer text", editedBody: "This can be nil here; guard it.", origin: .reviewer)
        let anchoredB = Finding(reviewID: review.id, severity: .nit, title: "Naming", path: "src/b.swift", line: 3, body: "Rename `x` to `count`.", origin: .discussion)
        let outside = Finding(reviewID: review.id, severity: .shouldFix, title: "Missing migration test", path: "db/migrate.sql", line: 40, body: "Add a test for the down migration.", origin: .byOperator)
        let unticked = Finding(reviewID: review.id, severity: .nit, title: "Ignored", path: "src/a.swift", line: 1, body: "not posted", origin: .reviewer, included: false)
        let noAnchor = Finding(reviewID: review.id, severity: .nit, title: "PR body", body: "The description promises a flag the code lacks.", origin: .reviewer)

        let payload = ReviewPostPayload.build(review: review, findings: [anchoredA, anchoredB, outside, unticked, noAnchor], changedPaths: ["src/a.swift", "src/b.swift"])

        XCTAssertEqual(payload.event, "REQUEST_CHANGES")
        XCTAssertEqual(payload.comments.count, 2)
        XCTAssertEqual(payload.comments[0], ReviewComment(path: "src/a.swift", line: 12, body: "This can be nil here; guard it."))
        XCTAssertEqual(payload.comments[0].side, "RIGHT")
        XCTAssertEqual(payload.comments[1], ReviewComment(path: "src/b.swift", line: 3, body: "Rename `x` to `count`."))
        XCTAssertEqual(payload.outsideDiff.map(\.id), [outside.id, noAnchor.id])
        XCTAssertTrue(payload.body.hasPrefix("Operator's summary."))
        XCTAssertTrue(payload.body.contains(ReviewPostPayload.outsideHeading))
        XCTAssertTrue(payload.body.contains("- **Should fix** `db/migrate.sql:40` — Add a test for the down migration."))
        XCTAssertTrue(payload.body.contains("- **Nit** PR body — The description promises a flag the code lacks."))
        XCTAssertFalse(payload.body.contains("not posted"))
        XCTAssertFalse(payload.body.contains("reviewer text"))
    }

    func testVerdictAndSummaryFallBackToTheReviewers() {
        var review = PullRequestBriefTests.sampleReview()
        review.suggestedVerdict = .approve
        review.summary = "Looks good."
        let payload = ReviewPostPayload.build(review: review, findings: [], changedPaths: [])
        XCTAssertEqual(payload.event, "APPROVE")
        XCTAssertEqual(payload.body, "Looks good.")
        XCTAssertTrue(payload.comments.isEmpty)
        review.verdict = .comment
        XCTAssertEqual(ReviewPostPayload.build(review: review, findings: [], changedPaths: []).event, "COMMENT")
    }

    func testFoldingCommentsIntoBody() {
        var review = PullRequestBriefTests.sampleReview()
        review.summary = "S"
        let a = Finding(reviewID: review.id, severity: .blocking, title: "A", path: "src/a.swift", line: 12, body: "fix a", origin: .reviewer)
        let o = Finding(reviewID: review.id, severity: .nit, title: "O", body: "outside", origin: .reviewer)
        let payload = ReviewPostPayload.build(review: review, findings: [a, o], changedPaths: ["src/a.swift"])
        XCTAssertEqual(payload.comments.count, 1)
        let folded = payload.foldingCommentsIntoBody(findings: [a, o])
        XCTAssertTrue(folded.comments.isEmpty)
        XCTAssertEqual(folded.outsideDiff.map(\.id), [o.id, a.id])
        XCTAssertTrue(folded.body.hasPrefix("S"))
        XCTAssertEqual(folded.body.components(separatedBy: ReviewPostPayload.outsideHeading).count, 2)
        XCTAssertTrue(folded.body.contains("`src/a.swift:12` — fix a"))
        XCTAssertTrue(folded.body.contains("O — outside"))
    }
}
