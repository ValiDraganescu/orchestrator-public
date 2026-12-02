import XCTest
@testable import OrchestratorPullRequests

final class ReviewSummaryWriterTests: XCTestCase {
    private let reviewID = "r"

    func testInputCarriesTheVerdictAndEachComment() {
        let a = Finding(reviewID: reviewID, severity: .blocking, title: "Null deref", path: "src/a.swift", line: 12, body: "reviewer text", editedBody: "Guard it.\nIt can be nil.", origin: .reviewer)
        let b = Finding(reviewID: reviewID, severity: .nit, title: "PR body", body: "Mention the flag.", origin: .reviewer)
        let input = ReviewSummaryWriter.input(verdict: .requestChanges, findings: [a, b])
        XCTAssertTrue(input.hasPrefix("Verdict: request_changes"))
        XCTAssertTrue(input.contains("1. [Blocking] Null deref (src/a.swift:12)"))
        XCTAssertTrue(input.contains("   Guard it.\n   It can be nil."), "the posted (edited) body")
        XCTAssertFalse(input.contains("reviewer text"))
        XCTAssertTrue(input.contains("2. [Nit] PR body\n   Mention the flag."))
    }

    func testInstructionsForbidRestatingThePR() {
        XCTAssertTrue(ReviewSummaryWriter.arguments.contains("--tools"))
    }

    func testParse() {
        XCTAssertEqual(ReviewSummaryWriter.parse("  Fix two things.\n- a\n"), "Fix two things.\n- a")
        XCTAssertNil(ReviewSummaryWriter.parse("none"))
        XCTAssertNil(ReviewSummaryWriter.parse("  \n"))
    }

    func testFallbackListsTheAsksAndCountsTheNits() {
        let blocking = Finding(reviewID: reviewID, severity: .blocking, title: "Null deref", path: "src/a.swift", line: 12, body: "b", origin: .reviewer)
        let should = Finding(reviewID: reviewID, severity: .shouldFix, title: "Missing test", body: "b", origin: .reviewer)
        let nit = Finding(reviewID: reviewID, severity: .nit, title: "Naming", body: "b", origin: .reviewer)
        let text = ReviewSummaryWriter.fallback(verdict: .requestChanges, findings: [should, nit, blocking, nit])
        XCTAssertEqual(text, """
        Please address the following before this can merge:
        - **Blocking** in `src/a.swift`: Null deref
        - **Should fix**: Missing test
        Plus 2 small nits inline.
        """)
        XCTAssertEqual(ReviewSummaryWriter.fallback(verdict: .approve, findings: [nit]), "Approved, with a few things worth a follow-up:\nOnly one small nit, see the inline comments.")
        XCTAssertEqual(ReviewSummaryWriter.fallback(verdict: .comment, findings: []), "")
    }

    func testNoFindingsWritesNothing() async {
        let text = await ReviewSummaryWriter.write(verdict: .approve, findings: [])
        XCTAssertEqual(text, "")
    }
}
