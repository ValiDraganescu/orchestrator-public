import XCTest
@testable import OrchestratorPullRequests

final class GitHubRemoteParsingTests: XCTestCase {
    func testSSHForms() {
        XCTAssertEqual(GitHubRemote.parse(originURL: "git@github.com:acme-corp/bookings-api.git"),
                       GitHubRemote(host: "github.com", owner: "acme-corp", repo: "bookings-api"))
        XCTAssertEqual(GitHubRemote.parse(originURL: "ssh://git@github.com/ValiDraganescu/orchestrator.git"),
                       GitHubRemote(host: "github.com", owner: "ValiDraganescu", repo: "orchestrator"))
        XCTAssertEqual(GitHubRemote.parse(originURL: "git@github.com:owner/repo")?.repo, "repo")
    }

    func testHTTPSForms() {
        XCTAssertEqual(GitHubRemote.parse(originURL: "https://github.com/owner/repo.git"),
                       GitHubRemote(host: "github.com", owner: "owner", repo: "repo"))
        XCTAssertEqual(GitHubRemote.parse(originURL: "https://github.com/owner/repo"),
                       GitHubRemote(host: "github.com", owner: "owner", repo: "repo"))
        XCTAssertEqual(GitHubRemote.parse(originURL: "https://user@GitHub.com/owner/repo/\n")?.host, "github.com")
        XCTAssertEqual(GitHubRemote.parse(originURL: "https://ghe.example.com/team/thing.git")?.slug, "team/thing")
    }

    func testRejectsNonRepositoryURLs() {
        XCTAssertNil(GitHubRemote.parse(originURL: ""))
        XCTAssertNil(GitHubRemote.parse(originURL: "/Users/me/git/local-repo"))
        XCTAssertNil(GitHubRemote.parse(originURL: "https://github.com/onlyowner"))
        XCTAssertNil(GitHubRemote.parse(originURL: "not a url"))
    }
}

final class GitHubCLIDecodingTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testOpenListDecodes() throws {
        let list = try GitHubCLI.Decode.summaries(fixture("gh-pr-list-open"))
        XCTAssertEqual(list.count, 2)
        let pr = try XCTUnwrap(list.first { $0.number == 198 })
        XCTAssertEqual(pr.title, "feat(vouchers): spend and give back GiftBox vouchers on voucher events")
        XCTAssertEqual(pr.author, "octocat")
        XCTAssertEqual(pr.headRef, "feature/taskm5r-handle-voucher-event-redeem-cancel")
        XCTAssertEqual(pr.baseRef, "main")
        XCTAssertEqual(pr.headSHA, "cc50696660cf4d1e520f67c8fc8552193e6a3a9b")
        XCTAssertEqual(pr.state, .open)
        XCTAssertFalse(pr.isDraft)
        XCTAssertEqual(pr.additions, 2048)
        XCTAssertEqual(pr.deletions, 795)
        XCTAssertEqual(pr.changedFiles, 48)
        XCTAssertNil(pr.mergedAt)
        XCTAssertEqual(pr.url, "https://github.com/acme-corp/bookings-api/pull/198")
        XCTAssertEqual(pr.checks, .passing(total: 4))
        XCTAssertNil(pr.baseSHA, "an older gh without baseRefOid still decodes")
        XCTAssertTrue(GitHubCLI.listFields.contains(",baseRefOid,"))
    }

    func testMergedListDecodes() throws {
        let list = try GitHubCLI.Decode.summaries(fixture("gh-pr-list-merged"))
        XCTAssertEqual(list.count, 3)
        for pr in list {
            XCTAssertEqual(pr.state, .merged)
            XCTAssertNotNil(pr.mergedAt)
        }
        XCTAssertEqual(list.first?.number, 196)
    }

    func testDetailDecodes() throws {
        let d = try GitHubCLI.Decode.detail(fixture("gh-pr-view-198"))
        XCTAssertEqual(d.summary.number, 198)
        XCTAssertTrue(d.body.contains("## Summary"))
        XCTAssertGreaterThan(d.commitCount, 0)
        XCTAssertEqual(d.checks.count, 4)
        XCTAssertEqual(d.checks.map(\.status), [.success, .success, .success, .success])
        XCTAssertEqual(d.checks.first?.name, "Head commit already tested")
        XCTAssertEqual(d.checks.first?.durationSeconds, 4)
        XCTAssertEqual(d.files.count, d.summary.changedFiles)
        XCTAssertEqual(d.summary.baseSHA, "e3b4f1c9a7d2065b8c1f4e9a0d3b7c2e5f6a8b91", "baseRefOid is the pin startReview records")
        let f = try XCTUnwrap(d.files.first { $0.path == "feature-development/CONTEXT.md" })
        XCTAssertEqual(f.additions, 1)
        XCTAssertEqual(f.deletions, 1)
        XCTAssertEqual(f.status, "modified")
        XCTAssertTrue(d.files.contains { $0.status == "added" })
    }

    func testCheckRollup() {
        func c(_ s: CheckStatus) -> PullRequestCheck { PullRequestCheck(name: s.rawValue, status: s) }
        XCTAssertEqual(GitHubCLI.Decode.rollup([]), .none)
        XCTAssertEqual(GitHubCLI.Decode.rollup([c(.success), c(.skipped)]), .passing(total: 2))
        XCTAssertEqual(GitHubCLI.Decode.rollup([c(.success), c(.pending), c(.pending)]), .pending(done: 1, total: 3))
        XCTAssertEqual(GitHubCLI.Decode.rollup([c(.success), c(.pending), c(.failure)]), .failing(failed: 1, total: 3))
    }

    func testStatusContextShapeAndConclusions() throws {
        let json = """
        [{"number":1,"title":"t","author":{"login":"a"},"headRefName":"h","baseRefName":"main","headRefOid":"abc","state":"OPEN",
          "createdAt":"2026-10-16T09:00:00Z","updatedAt":"2026-10-16T09:00:00Z","url":"u",
          "statusCheckRollup":[
            {"__typename":"StatusContext","context":"ci/travis","state":"FAILURE","targetUrl":"x"},
            {"__typename":"CheckRun","name":"build","status":"IN_PROGRESS","conclusion":null},
            {"__typename":"CheckRun","name":"lint","status":"COMPLETED","conclusion":"CANCELLED"}
          ]}]
        """
        let list = try GitHubCLI.Decode.summaries(Data(json.utf8))
        XCTAssertEqual(list[0].checks, .failing(failed: 1, total: 3))
        XCTAssertEqual(list[0].additions, 0)
    }

    func testAuthStatusParsing() {
        let text = """
        github.com
          ✓ Logged in to github.com account ValiDraganescu (keyring)
          - Active account: true
          - Git operations protocol: ssh
          - Token: gho_************************************
          - Token scopes: 'admin:public_key', 'gist', 'read:org', 'repo'
        """
        let s = GitHubCLI.Decode.authStatus(text)
        XCTAssertEqual(s?.login, "ValiDraganescu")
        XCTAssertEqual(s?.host, "github.com")
        XCTAssertEqual(s?.scopes, ["admin:public_key", "gist", "read:org", "repo"])
        XCTAssertNil(GitHubCLI.Decode.authStatus("You are not logged into any GitHub hosts."))
    }

    func testReviewPayloadShape() throws {
        let data = GitHubCLI.reviewPayload(commitID: "abc", event: "APPROVE", body: "LGTM", comments: [ReviewComment(path: "a.swift", line: 3, body: "x")])
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["commit_id"] as? String, "abc")
        XCTAssertEqual(obj["event"] as? String, "APPROVE")
        let comments = try XCTUnwrap(obj["comments"] as? [[String: Any]])
        XCTAssertEqual(comments[0]["side"] as? String, "RIGHT")
        XCTAssertEqual(comments[0]["line"] as? Int, 3)
    }

    func testPostedReviewDecodes() throws {
        let posted = try GitHubCLI.Decode.postedReview(Data(#"{"id": 1234567, "html_url": "https://github.com/o/r/pull/1#pullrequestreview-1234567", "state": "APPROVED"}"#.utf8))
        XCTAssertEqual(posted.id, 1234567)
        XCTAssertTrue(posted.htmlURL.hasSuffix("1234567"))
    }

    func testReviewRequestedFollowsTheLogin() throws {
        let data = try fixture("gh-pr-list-open")
        let withLogin = try GitHubCLI.Decode.summaries(data, login: "validraganescu")
        let pr198 = try XCTUnwrap(withLogin.first { $0.number == 198 })
        XCTAssertTrue(pr198.reviewRequested, "case-insensitive on the login")
        XCTAssertEqual(pr198.requestedReviewers, ["ValiDraganescu"], "teams are not expanded")
        let pr197 = try XCTUnwrap(withLogin.first { $0.number == 197 })
        XCTAssertFalse(pr197.reviewRequested)
        XCTAssertEqual(pr197.requestedReviewers, [])

        let anonymous = try GitHubCLI.Decode.summaries(data)
        XCTAssertFalse(try XCTUnwrap(anonymous.first { $0.number == 198 }).reviewRequested, "unknown login never claims a request")
        XCTAssertTrue(try GitHubCLI.Decode.detail(fixture("gh-pr-view-198"), login: "ValiDraganescu").summary.reviewRequested)
        XCTAssertFalse(try GitHubCLI.Decode.detail(fixture("gh-pr-view-198")).summary.reviewRequested)
        XCTAssertTrue(GitHubCLI.listFields.hasSuffix(",reviewRequests"))
    }

    func testLoginComesFromGHAPIUser() throws {
        var seen: [[String]] = []
        let cli = GitHubCLI(runner: { args, _, _ in
            seen.append(args)
            return (0, Data("ValiDraganescu\n".utf8), "")
        })
        XCTAssertEqual(try cli.login(host: "ghe.example.com"), "ValiDraganescu")
        XCTAssertEqual(seen, [["api", "--hostname", "ghe.example.com", "user", "--jq", ".login"]])
        let empty = GitHubCLI(runner: { _, _, _ in (0, Data(), "") })
        XCTAssertThrowsError(try empty.login(host: "github.com"))
    }

    func testAFailedPostShowsGitHubsReasonAndOnlyAnchorsFold() {
        let reply = #"{"message":"Unprocessable Entity","errors":["Review Can not request changes on your own pull request"],"status":"422"}"#
        let cli = GitHubCLI(runner: { _, _, _ in (1, Data(reply.utf8), "gh: Unprocessable Entity (HTTP 422)") })
        XCTAssertThrowsError(try cli.postReview(remote: GitHubRemote(owner: "o", repo: "r"), number: 1, commitID: "abc", event: "REQUEST_CHANGES", body: "b", comments: [])) { error in
            guard case PullRequestError.ghFailed(_, let output) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(output.contains("HTTP 422"))
            XCTAssertTrue(output.contains("Can not request changes on your own pull request"), output)
            XCTAssertFalse(GitHubCLI.isAnchorRejection(output), "folding the comments doesn't fix this one")
        }
        XCTAssertTrue(GitHubCLI.isAnchorRejection("gh: Unprocessable Entity (HTTP 422) · Unprocessable Entity: Line could not be resolved"))
        XCTAssertTrue(GitHubCLI.isAnchorRejection("pull_request_review_thread.line must be part of the diff"))
        XCTAssertEqual(GitHubCLI.apiErrorReason(Data(#"{"message":"Validation Failed","errors":[{"resource":"PullRequestReview","field":"event","code":"invalid"}]}"#.utf8)),
                       "Validation Failed: PullRequestReview event invalid")
        XCTAssertNil(GitHubCLI.apiErrorReason(Data("not json".utf8)))
    }

    func testRunnerFailureBecomesGHFailed() {
        let cli = GitHubCLI(runner: { _, _, _ in (1, Data(), "gh: Not Found (HTTP 404)") })
        XCTAssertThrowsError(try cli.listPullRequests(remote: GitHubRemote(owner: "o", repo: "r"), state: .open, limit: 5)) { error in
            guard case PullRequestError.ghFailed(let command, let output) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(command.hasPrefix("gh pr list"))
            XCTAssertTrue(output.contains("404"))
        }
    }
}
