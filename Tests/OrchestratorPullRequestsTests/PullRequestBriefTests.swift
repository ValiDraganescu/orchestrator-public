import XCTest
@testable import OrchestratorPullRequests

final class PullRequestBriefTests: XCTestCase {
    static func sampleDetail(number: Int = 198) -> PullRequestDetail {
        let summary = PullRequestSummary(
            number: number, title: "feat: vouchers", author: "octocat",
            headRef: "feature/x", baseRef: "main", headSHA: "cc50696660cf4d1e520f67c8fc8552193e6a3a9b",
            isDraft: false, state: .open, additions: 20, deletions: 5, changedFiles: 2,
            createdAt: Date(), updatedAt: Date(), url: "https://github.com/o/r/pull/\(number)", checks: .passing(total: 2)
        )
        return PullRequestDetail(
            summary: summary, body: "## Summary\nDoes things.", commitCount: 3,
            checks: [PullRequestCheck(name: "Test", status: .success), PullRequestCheck(name: "Lint", status: .failure)],
            files: [PullRequestFile(path: "src/a.swift", additions: 10, deletions: 2, status: "modified"),
                    PullRequestFile(path: "src/b.swift", additions: 10, deletions: 3, status: "added")]
        )
    }

    static func sampleReview(projectID: UUID = UUID(), sessionID: UUID? = nil, status: ReviewStatus = .active) -> ReviewRecord {
        ReviewRecord(projectID: projectID, remote: GitHubRemote(owner: "o", repo: "r"), number: 198,
                     headSHA: "cc50696660cf4d1e520f67c8fc8552193e6a3a9b", baseRef: "main",
                     worktreePath: "/tmp/r-worktrees/pr-198", branch: "pr/198-cc50696", sessionID: sessionID, status: status)
    }

    func testBriefPinsTheBaseWhenTheReviewHasOne() {
        var review = Self.sampleReview()
        review.baseSHA = "ba5e0123456789abcdef0123456789abcdef0123"
        let brief = PullRequestBrief.firstPass(review: review, detail: Self.sampleDetail(), address: "pr-review:1A2B3C4D")
        XCTAssertTrue(brief.contains("Base: main at ba5e01234567"))
        XCTAssertTrue(brief.contains("`git diff ba5e0123456789abcdef0123456789abcdef0123...cc50696660cf4d1e520f67c8fc8552193e6a3a9b`"), "pinned to the PR head, not the worktree's HEAD")
        XCTAssertFalse(brief.contains("git diff origin/main"))
    }

    func testBriefCarriesTheReviewsFacts() {
        let review = Self.sampleReview()
        let brief = PullRequestBrief.firstPass(review: review, detail: Self.sampleDetail(), address: "pr-review:1A2B3C4D")
        XCTAssertTrue(brief.contains("o/r #198: feat: vouchers"))
        XCTAssertTrue(brief.contains("/tmp/r-worktrees/pr-198"))
        XCTAssertTrue(brief.contains("origin/main"))
        XCTAssertTrue(brief.contains("Test: success, Lint: failure"))
        XCTAssertTrue(brief.contains("to `pr-review:1A2B3C4D`"))
        XCTAssertTrue(brief.contains("VERDICT: approve"))
        XCTAssertTrue(brief.contains("VERDICT: comment"))
        XCTAssertTrue(brief.contains("VERDICT: request_changes"))
        XCTAssertTrue(brief.contains("https://github.com/o/r/pull/198"))
    }

    func testReportParsing() {
        let r = PullRequestReport.parse("VERDICT: request_changes\nThe PR does X.\n\nBut Y breaks.")
        XCTAssertEqual(r?.verdict, .requestChanges)
        XCTAssertEqual(r?.summary, "The PR does X.\n\nBut Y breaks.")
        XCTAssertEqual(PullRequestReport.parse("\n  **VERDICT:** Approve.\nFine.")?.verdict, .approve)
        XCTAssertEqual(PullRequestReport.parse("verdict: Request Changes\n")?.verdict, .requestChanges)
        XCTAssertEqual(PullRequestReport.parse("VERDICT: comment")?.summary, "")
        XCTAssertNil(PullRequestReport.parse("STATUS: DONE\nnope"))
        XCTAssertNil(PullRequestReport.parse("VERDICT: maybe"))
        XCTAssertNil(PullRequestReport.parse(""))
    }

    func testAddressIsStableAndDistinctFromTheProject() {
        let pid = UUID()
        XCTAssertEqual(PullRequestAddress.inboxID(projectID: pid), PullRequestAddress.inboxID(projectID: pid))
        XCTAssertNotEqual(PullRequestAddress.inboxID(projectID: pid), pid)
        XCTAssertNotEqual(PullRequestAddress.inboxID(projectID: pid), PullRequestAddress.inboxID(projectID: UUID()))
        let address = PullRequestAddress.managerAddress(projectID: pid)
        XCTAssertTrue(address.hasPrefix("pr-review:"))
        XCTAssertEqual(address.count, "pr-review:".count + 8)
    }
}
