import XCTest
@testable import OrchestratorPullRequests

final class ReviewTestPushTests: XCTestCase {
    private let head = "aaaaaaa1111111111111111111111111111111111"
    private let local = "bbbbbbb2222222222222222222222222222222222"

    private func target(head: String? = nil, cross: Bool = false, canModify: Bool = false) -> PushTarget {
        PushTarget(branch: "feature/x", headSHA: head ?? self.head, isCrossRepository: cross, owner: "someone", repo: "fork", maintainerCanModify: canModify)
    }

    private let testCommit = ReviewerCommit(sha: "ccccccc3333333333333333333333333333333333", subject: "test: reproduce expiry", files: ["src/vouchers/apply.test.ts"])

    func testTestPaths() {
        for path in ["src/a.test.ts", "src/a.spec.tsx", "pkg/a_test.go", "tests/test_api.py", "test_api.py", "spec/models/user_spec.rb",
                     "Tests/OrchestratorCoreTests/FooTests.swift", "src/__tests__/a.ts", "app/src/test/java/FooTest.java",
                     "src/__snapshots__/a.test.ts.snap", "e2e/login.ts", "testdata/input.json"] {
            XCTAssertTrue(TestPaths.isTest(path), path)
        }
        for path in ["src/a.ts", "src/testing.ts", "src/contest.ts", "Sources/Test.swift", "src/latest/a.ts", "package.json", "src/attestation.go"] {
            XCTAssertFalse(TestPaths.isTest(path), path)
        }
    }

    func testParseLog() {
        let log = "\u{1e}abc1234def\ttest: one\nWhy it fails.\nRun: pnpm vitest run src/a.test.ts\n\u{1d}\n\nsrc/a.test.ts\nsrc/b.test.ts\n\u{1e}0123456789\ttest: two\n\u{1d}\n\ntests/x.py\n"
        let commits = ReviewerCommit.parseLog(log)
        XCTAssertEqual(commits.map(\.subject), ["test: one", "test: two"])
        XCTAssertEqual(commits[0].files, ["src/a.test.ts", "src/b.test.ts"])
        XCTAssertEqual(commits[0].run, "pnpm vitest run src/a.test.ts")
        XCTAssertEqual(commits[1].files, ["tests/x.py"])
        XCTAssertNil(commits[1].run)
    }

    func testDecide() {
        XCTAssertEqual(ReviewTestPush.decide(commits: [], target: target(), reviewHead: head, localHead: local, originURL: nil), .nothing)
        XCTAssertEqual(ReviewTestPush.decide(commits: [testCommit], target: target(), reviewHead: head, localHead: local, originURL: nil),
                       .push(remote: "origin", branch: "feature/x"), "same repo: push to origin")
        XCTAssertEqual(ReviewTestPush.decide(commits: [testCommit], target: target(head: local), reviewHead: head, localHead: local, originURL: nil),
                       .alreadyPushed, "a retry after the push went out")

        guard case .refuse(let moved) = ReviewTestPush.decide(commits: [testCommit], target: target(head: "ddddddd"), reviewHead: head, localHead: local, originURL: nil) else { return XCTFail() }
        XCTAssertTrue(moved.contains("moved since"))

        var fix = testCommit
        fix.files.append("src/vouchers/apply.ts")
        guard case .refuse(let notTest) = ReviewTestPush.decide(commits: [fix], target: target(), reviewHead: head, localHead: local, originURL: nil) else { return XCTFail() }
        XCTAssertTrue(notTest.contains("`src/vouchers/apply.ts`"))

        guard case .refuse(let fork) = ReviewTestPush.decide(commits: [testCommit], target: target(cross: true), reviewHead: head, localHead: local, originURL: "git@github.com:o/r.git") else { return XCTFail() }
        XCTAssertTrue(fork.contains("doesn't allow edits by maintainers"))
        XCTAssertEqual(ReviewTestPush.decide(commits: [testCommit], target: target(cross: true, canModify: true), reviewHead: head, localHead: local, originURL: "git@github.com:o/r.git"),
                       .push(remote: "git@github.com:someone/fork.git", branch: "feature/x"))
    }

    func testForkURLFollowsOriginsStyle() {
        XCTAssertEqual(ReviewTestPush.forkURL(originURL: "git@github.com:o/r.git", owner: "f", repo: "r2"), "git@github.com:f/r2.git")
        XCTAssertEqual(ReviewTestPush.forkURL(originURL: "https://github.com/o/r.git", owner: "f", repo: "r2"), "https://github.com/f/r2.git")
        XCTAssertEqual(ReviewTestPush.forkURL(originURL: "ssh://git@github.com/o/r.git", owner: "f", repo: "r2"), "ssh://git@github.com/f/r2.git")
        XCTAssertNil(ReviewTestPush.forkURL(originURL: nil, owner: "f", repo: "r2"))
    }

    func testSectionGivesTheAuthorTheSteps() {
        let pr = "https://github.com/o/r/pull/7"
        XCTAssertNil(ReviewTestPush.section(.none, prURL: pr, branch: "feature/x", patch: nil))
        var commit = testCommit
        commit.run = "pnpm vitest run src/vouchers/apply.test.ts"
        let pushed = ReviewTestPush.section(.pushed([commit]), prURL: pr, branch: "feature/x", patch: nil) ?? ""
        XCTAssertTrue(pushed.hasPrefix(ReviewTestPush.heading))
        XCTAssertTrue(pushed.contains("- [`ccccccc`](https://github.com/o/r/pull/7/commits/\(testCommit.sha)) test: reproduce expiry"))
        XCTAssertTrue(pushed.contains("git switch feature/x\n   git pull --rebase origin feature/x"))
        XCTAssertTrue(pushed.contains("   pnpm vitest run src/vouchers/apply.test.ts"))
        XCTAssertTrue(pushed.contains("git add -A\n   git commit -m \"fix: <what you fixed>\"\n   git push origin feature/x"))

        let kept = ReviewTestPush.section(.notPushed(reason: "the PR comes from a fork", commits: [testCommit]), prURL: pr, branch: "feature/x", patch: "From ccc\n+test") ?? ""
        XCTAssertTrue(kept.contains("Not pushed to this branch (the PR comes from a fork)"))
        XCTAssertTrue(kept.contains("git am review-tests.patch"))
        XCTAssertTrue(kept.contains("with the project's test command"), "no Run: line, a generic step")
        XCTAssertTrue(kept.hasSuffix("```diff\nFrom ccc\n+test\n```\n\n</details>"))
        let huge = ReviewTestPush.section(.notPushed(reason: "r", commits: [testCommit]), prURL: pr, branch: "b", patch: String(repeating: "x", count: 50_000)) ?? ""
        XCTAssertFalse(huge.contains("```diff"), "too big to inline")
        XCTAssertTrue(huge.contains("ask the reviewer for the patch"))
    }

}
