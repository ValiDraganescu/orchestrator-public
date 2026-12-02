import XCTest
import OrchestratorCore
@testable import OrchestratorPullRequests

/// Store behaviour that needs neither git nor a terminal: the `gh` login
/// cache behind `refresh`, and the start-again rule as data.
@MainActor
final class PullRequestStoreTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pr-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// A fake project: a folder whose `.git/config` names a GitHub origin.
    private func project(_ name: String, origin: String) throws -> RootProject {
        let root = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "[remote \"origin\"]\n\turl = \(origin)\n".write(to: root.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)
        return RootProject(cwd: root.path)
    }

    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testLoginIsLookedUpOncePerHostAndMarksReviewRequests() async throws {
        let open = try fixture("gh-pr-list-open")
        let merged = try fixture("gh-pr-list-merged")
        let counter = CallCounter()
        let gh = GitHubCLI(runner: { args, _, _ in
            if args.first == "api" && args.contains("user") {
                counter.increment("user:" + (args.dropFirst(2).first ?? "?"))
                return (0, Data("ValiDraganescu\n".utf8), "")
            }
            counter.increment("list")
            let state = args[args.firstIndex(of: "--state")! + 1]
            return (0, state == "open" ? open : merged, "")
        })
        let store = PullRequestStore(databasePath: dir.appendingPathComponent("pull-requests.sqlite").path, gh: gh)
        let a = try project("a", origin: "git@github.com:acme-corp/bookings-api.git")
        let b = try project("b", origin: "https://github.com/ValiDraganescu/orchestrator.git")

        XCTAssertNil(store.gitHubLogin(project: a))
        await store.refresh(project: a)
        XCTAssertEqual(store.gitHubLogin(project: a), "ValiDraganescu")
        XCTAssertEqual(store.logins[a.id], "ValiDraganescu")
        XCTAssertEqual(counter.count("user:github.com"), 1)
        XCTAssertEqual(store.pullRequests[a.id]?.first { $0.number == 198 }?.reviewRequested, true)
        XCTAssertEqual(store.pullRequests[a.id]?.first { $0.number == 197 }?.reviewRequested, false)

        await store.refresh(project: a)
        await store.refresh(project: b)
        XCTAssertEqual(counter.count("user:github.com"), 1, "cached per host across refreshes and projects")
        XCTAssertEqual(store.gitHubLogin(project: b), "ValiDraganescu")
        XCTAssertEqual(counter.count("list"), 6)
    }

    func testRefreshStillListsWhenTheLoginLookupFails() async throws {
        let open = try fixture("gh-pr-list-open")
        let gh = GitHubCLI(runner: { args, _, _ in
            if args.first == "api" { return (1, Data(), "gh: HTTP 401") }
            return (0, open, "")
        })
        let store = PullRequestStore(databasePath: dir.appendingPathComponent("pull-requests.sqlite").path, gh: gh)
        let a = try project("a", origin: "git@github.com:o/r.git")
        await store.refresh(project: a)
        XCTAssertNil(store.gitHubLogin(project: a))
        XCTAssertNil(store.refreshErrors[a.id])
        XCTAssertEqual(store.pullRequests[a.id]?.count, 2)
        XCTAssertEqual(store.pullRequests[a.id]?.allSatisfy { !$0.reviewRequested }, true)
    }

    func testStartAgainReusesADetachedReviewOfTheSameHeadOnly() {
        let project = UUID()
        let head = "cc50696660cf4d1e520f67c8fc8552193e6a3a9b"
        let detachedSameHead = PullRequestBriefTests.sampleReview(projectID: project, status: .detached)
        var detachedOldHead = PullRequestBriefTests.sampleReview(projectID: project, status: .detached)
        detachedOldHead.headSHA = "0ld0ld0"
        let active = PullRequestBriefTests.sampleReview(projectID: project, sessionID: UUID(), status: .active)
        let posted = PullRequestBriefTests.sampleReview(projectID: project, status: .posted)
        let discarded = PullRequestBriefTests.sampleReview(projectID: project, status: .discarded)
        var otherPR = PullRequestBriefTests.sampleReview(projectID: project, status: .detached)
        otherPR.number = 7
        let otherProject = PullRequestBriefTests.sampleReview(projectID: UUID(), status: .detached)
        let all = [posted, active, detachedOldHead, detachedSameHead, discarded, otherPR, otherProject]

        let plan = PullRequestStore.startPlan(reviews: all, projectID: project, number: 198, headSHA: head)
        XCTAssertEqual(plan.reuse?.id, detachedSameHead.id)
        XCTAssertEqual(Set(plan.discard.map(\.id)), [active.id, detachedOldHead.id], "live and moved-head reviews go; posted, discarded and unrelated stay")

        // Head moved: nothing to reuse, every live / detached review of the PR is discarded.
        let moved = PullRequestStore.startPlan(reviews: all, projectID: project, number: 198, headSHA: "n3wh34d")
        XCTAssertNil(moved.reuse)
        XCTAssertEqual(Set(moved.discard.map(\.id)), [active.id, detachedOldHead.id, detachedSameHead.id])

        // An active review of the same head is not reused either.
        XCTAssertNil(PullRequestStore.startPlan(reviews: [active], projectID: project, number: 198, headSHA: head).reuse)
    }

    func testNeedsFirstPassUntilTheReportIsRead() {
        var r = PullRequestBriefTests.sampleReview(status: .active)
        XCTAssertTrue(PullRequestStore.needsFirstPass(r))
        r.status = .starting
        XCTAssertTrue(PullRequestStore.needsFirstPass(r))
        r.firstPassFinishedAt = Date()
        XCTAssertFalse(PullRequestStore.needsFirstPass(r), "reported: a resume is a plain resume")
        r.firstPassFinishedAt = nil
        for status in [ReviewStatus.detached, .posted, .discarded] {
            r.status = status
            XCTAssertFalse(PullRequestStore.needsFirstPass(r), "\(status)")
        }
    }

    func testResumeRearmsAFirstPassThatNeverFinished() async throws {
        let gh = GitHubCLI(runner: { _, _, _ in (1, Data(), "gh must not be called: the detail is cached") })
        let store = PullRequestStore(databasePath: dir.appendingPathComponent("pull-requests.sqlite").path, gh: gh)
        let created = Date(timeIntervalSinceNow: -600)
        var review = PullRequestBriefTests.sampleReview(sessionID: UUID(), status: .active)
        review.createdAt = created
        review.firstPassStartedAt = created
        store.insertForTesting(review, detail: PullRequestBriefTests.sampleDetail())
        XCTAssertFalse(store.awaitingFirstPass.contains(review.id), "a relaunch forgets the in-memory set")

        let brief = try await store.rearmFirstPassIfUnfinished(review: review)
        XCTAssertNotNil(brief)
        XCTAssertTrue(store.awaitingFirstPass.contains(review.id))
        let rearmed = try XCTUnwrap(store.review(id: review.id))
        XCTAssertEqual(rearmed.firstPassStartedAt.timeIntervalSinceNow, 0, accuracy: 5)
        XCTAssertEqual(rearmed.createdAt.timeIntervalSince1970, created.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(store.reviewerOrigin(for: rearmed), .reviewer)
        // Persisted: the clock survives the next relaunch.
        let again = PullRequestStore(databasePath: store.databasePath, gh: gh)
        XCTAssertEqual(again.review(id: review.id)?.firstPassStartedAt.timeIntervalSince1970 ?? 0, rearmed.firstPassStartedAt.timeIntervalSince1970, accuracy: 0.001)

        // The report arrives: a later resume is a plain resume.
        store.handleReport(from: review.sessionID!, content: "VERDICT: approve\nFine.")
        let plain = try await store.rearmFirstPassIfUnfinished(review: review)
        XCTAssertNil(plain)
        XCTAssertFalse(store.awaitingFirstPass.contains(review.id))
    }

    func testPrepareForStartAgainKeepsTheDraftAndResetsTheSessionState() {
        var review = PullRequestBriefTests.sampleReview(status: .detached)
        review.suggestedVerdict = .requestChanges
        review.verdict = .comment
        review.summary = "reviewer said"
        review.editedSummary = "operator said"
        review.firstPassFinishedAt = Date()
        review.agent = "orc-pr-reviewer"
        let again = PullRequestStore.prepareForStartAgain(review, engine: .grok, model: "grok-4.7", effort: "high")
        XCTAssertEqual(again.id, review.id, "same record, so the findings stay attached")
        XCTAssertEqual(again.status, .starting)
        XCTAssertNil(again.sessionID)
        XCTAssertNil(again.firstPassFinishedAt)
        XCTAssertEqual(again.firstPassStartedAt.timeIntervalSinceNow, 0, accuracy: 5, "the clock restarts")
        XCTAssertEqual(again.engine, .grok)
        XCTAssertEqual(again.model, "grok-4.7")
        XCTAssertEqual(again.effort, "high")
        XCTAssertEqual(again.worktreePath, review.worktreePath)
        XCTAssertEqual(again.branch, review.branch)
        XCTAssertEqual(again.headSHA, review.headSHA)
        XCTAssertEqual(again.suggestedVerdict, .requestChanges)
        XCTAssertEqual(again.verdict, .comment)
        XCTAssertEqual(again.summary, "reviewer said")
        XCTAssertEqual(again.editedSummary, "operator said")
    }

    func testFindingsSurviveStartAgainOnTheSameRecord() throws {
        let gh = GitHubCLI(runner: { _, _, _ in (1, Data(), "") })
        let store = PullRequestStore(databasePath: dir.appendingPathComponent("pull-requests.sqlite").path, gh: gh)
        let review = PullRequestBriefTests.sampleReview(status: .detached)
        store.insertForTesting(review)
        _ = try store.addFinding(review: review, severity: .nit, title: "kept", path: nil, line: nil, body: "b", evidence: nil, origin: .reviewer)
        store.insertForTesting(PullRequestStore.prepareForStartAgain(review, engine: .claude, model: nil, effort: nil))
        XCTAssertEqual(store.findings(for: review).map(\.title), ["kept"])
        XCTAssertEqual(store.review(id: review.id)?.status, .starting)
    }

    /// Posting writes the summary from the included findings (never the
    /// reviewer's report text) and sends it as the review body; the
    /// operator's own summary is posted as is, with no writing.
    /// GitHub refuses an approval or a change request from the PR's own
    /// author (422), so on your own PR the review goes out as a comment.
    func testYourOwnPullRequestPostsAsAComment() async throws {
        let events = BodyLog()
        let gh = GitHubCLI(runner: { args, stdin, _ in
            if args.contains("user") { return (0, Data("OctoCat\n".utf8), "") }
            if args.contains("POST"), let stdin, let obj = try? JSONSerialization.jsonObject(with: stdin) as? [String: Any] {
                events.append(obj["event"] as? String ?? "")
                return (0, Data(#"{"id": 7, "html_url": "https://github.com/o/r/pull/198#pullrequestreview-7"}"#.utf8), "")
            }
            return (1, Data(), "unexpected gh call \(args)")
        })
        let store = PullRequestStore(databasePath: dir.appendingPathComponent("pull-requests.sqlite").path, gh: gh)
        let asked = FindingLog()
        store.writeSummary = { verdict, findings in asked.append(verdict, findings.map(\.title)); return "Fix it." }
        var review = PullRequestBriefTests.sampleReview()
        review.verdict = .requestChanges
        store.insertForTesting(review, detail: PullRequestBriefTests.sampleDetail())
        _ = try store.addFinding(review: review, severity: .blocking, title: "Null deref", path: "src/a.swift", line: 3, body: "Guard it.", evidence: nil, origin: .reviewer)

        let posted = try await store.postReview(review: review)
        XCTAssertEqual(events.values, ["COMMENT"], "the author is octocat, the login OctoCat")
        XCTAssertEqual(posted.verdict, .comment)
        XCTAssertEqual(asked.calls.first?.0, .comment, "the summary is written for what is posted")
        XCTAssertTrue(store.isOwnPullRequest(posted))
    }

    /// Only a rejected anchor is retried with the comments folded into the
    /// body; any other refusal is shown as it is.
    func testOnlyARejectedAnchorRetriesFolded() async throws {
        for (reason, folds) in [("Line could not be resolved", true), ("Can not approve your own pull request", false)] {
            let posts = BodyLog()
            let reply = #"{"message":"Unprocessable Entity","errors":["\#(reason)"]}"#
            let gh = GitHubCLI(runner: { args, stdin, _ in
                guard args.contains("POST"), let stdin, let obj = try? JSONSerialization.jsonObject(with: stdin) as? [String: Any] else { return (1, Data(), "no") }
                let comments = obj["comments"] as? [Any] ?? []
                posts.append("\(comments.count)")
                if !comments.isEmpty { return (1, Data(reply.utf8), "gh: Unprocessable Entity (HTTP 422)") }
                return (0, Data(#"{"id": 7, "html_url": "https://github.com/o/r/pull/198#pullrequestreview-7"}"#.utf8), "")
            })
            let store = PullRequestStore(databasePath: dir.appendingPathComponent("pull-requests-\(folds).sqlite").path, gh: gh)
            store.writeSummary = { _, _ in "Fix it." }
            let review = PullRequestBriefTests.sampleReview()
            store.insertForTesting(review, detail: PullRequestBriefTests.sampleDetail())
            _ = try store.addFinding(review: review, severity: .blocking, title: "Null deref", path: "src/a.swift", line: 3, body: "Guard it.", evidence: nil, origin: .reviewer)
            if folds {
                let posted = try await store.postReview(review: review)
                XCTAssertEqual(posts.values, ["1", "0"])
                XCTAssertEqual(posted.status, .posted)
            } else {
                do {
                    _ = try await store.postReview(review: review)
                    XCTFail("posted")
                } catch {
                    XCTAssertEqual(posts.values, ["1"], "not retried")
                    XCTAssertTrue("\(error.localizedDescription)".contains(reason), "\(error.localizedDescription)")
                }
            }
        }
    }

    func testPostWritesTheSummaryFromTheIncludedFindings() async throws {
        let bodies = BodyLog()
        let gh = GitHubCLI(runner: { args, stdin, _ in
            if args.contains("POST"), let stdin, let obj = try? JSONSerialization.jsonObject(with: stdin) as? [String: Any] {
                bodies.append(obj["body"] as? String ?? "")
                return (0, Data(#"{"id": 7, "html_url": "https://github.com/o/r/pull/198#pullrequestreview-7"}"#.utf8), "")
            }
            return (1, Data(), "unexpected gh call \(args)")
        })
        let store = PullRequestStore(databasePath: dir.appendingPathComponent("pull-requests.sqlite").path, gh: gh)
        let asked = FindingLog()
        store.writeSummary = { verdict, findings in
            asked.append(verdict, findings.map(\.title))
            return "Two things need to change."
        }
        var review = PullRequestBriefTests.sampleReview()
        review.suggestedVerdict = .requestChanges
        review.summary = "The PR adds vouchers."
        store.insertForTesting(review, detail: PullRequestBriefTests.sampleDetail())
        _ = try store.addFinding(review: review, severity: .blocking, title: "Null deref", path: "src/a.swift", line: 3, body: "Guard it.", evidence: nil, origin: .reviewer)
        let local = try store.addFinding(review: review, severity: .nit, title: "Kept local", path: nil, line: nil, body: "b", evidence: nil, origin: .reviewer)
        _ = try store.updateFinding(id: local.id, included: false)

        let posted = try await store.postReview(review: review)
        XCTAssertEqual(asked.calls.count, 1)
        XCTAssertEqual(asked.calls.first?.0, .requestChanges)
        XCTAssertEqual(asked.calls.first?.1, ["Null deref"], "only the included findings")
        XCTAssertEqual(bodies.values, ["Two things need to change."])
        XCTAssertEqual(posted.summary, "Two things need to change.")
        XCTAssertEqual(posted.status, .posted)
        XCTAssertNil(posted.sessionID, "the reviewer is closed once the review is out")
        XCTAssertNil(posted.worktreePath, "and its worktree removed")
        XCTAssertEqual(store.findings(for: posted).count, 2, "a posted review keeps its findings")

        var mine = PullRequestBriefTests.sampleReview()
        mine.id = UUID().uuidString
        mine.editedSummary = "My own words."
        store.insertForTesting(mine, detail: PullRequestBriefTests.sampleDetail())
        _ = try await store.postReview(review: mine)
        XCTAssertEqual(asked.calls.count, 1, "an operator's summary is not rewritten")
        XCTAssertEqual(bodies.values.last, "My own words.")
    }
}

private final class BodyLog: @unchecked Sendable {
    private var items: [String] = []
    private let lock = NSLock()
    func append(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
    var values: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

private final class FindingLog: @unchecked Sendable {
    private var items: [(ReviewVerdict, [String])] = []
    private let lock = NSLock()
    func append(_ v: ReviewVerdict, _ titles: [String]) { lock.lock(); items.append((v, titles)); lock.unlock() }
    var calls: [(ReviewVerdict, [String])] { lock.lock(); defer { lock.unlock() }; return items }
}

private final class CallCounter: @unchecked Sendable {
    private var counts: [String: Int] = [:]
    private let lock = NSLock()
    func increment(_ key: String) { lock.lock(); counts[key, default: 0] += 1; lock.unlock() }
    func count(_ key: String) -> Int { lock.lock(); defer { lock.unlock() }; return counts[key] ?? 0 }
}
