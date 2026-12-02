import XCTest
@testable import OrchestratorPullRequests

final class PullRequestModelTests: XCTestCase {

    func testEffectiveVerdictFallsBackToSuggestion() {
        var r = ReviewRecord(projectID: UUID(), remote: GitHubRemote(owner: "o", repo: "r"), number: 1, headSHA: "abc", baseRef: "main")
        XCTAssertEqual(r.effectiveVerdict, .comment)
        r.suggestedVerdict = .requestChanges
        XCTAssertEqual(r.effectiveVerdict, .requestChanges)
        r.verdict = .approve
        XCTAssertEqual(r.effectiveVerdict, .approve)
    }
}
