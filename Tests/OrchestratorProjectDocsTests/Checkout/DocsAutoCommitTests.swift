import XCTest
@testable import OrchestratorProjectDocs

final class DocsAutoCommitTests: XCTestCase {
    private var fixture: GitFixture!
    private var docs: URL { fixture.docs }

    override func setUp() async throws {
        fixture = try GitFixture()
        try await fixture.checkout.setUp(mainCheckout: fixture.repo)
    }

    override func tearDown() { fixture = nil }

    private func autoCommit(debounce: TimeInterval = 3, beforeCommit: DocsAutoCommit.BeforeCommit? = nil,
                            onOutcome: (@Sendable (DocsAutoCommit.Outcome) -> Void)? = nil) -> DocsAutoCommit {
        DocsAutoCommit(mainCheckout: fixture.repo, debounce: debounce, git: fixture.checkout.git,
                       beforeCommit: beforeCommit, onOutcome: onOutcome)
    }

    private func subjects() throws -> [String] {
        try fixture.git("log", "--format=%s", "refs/heads/project-docs").split(separator: "\n").map(String.init)
    }

    // MARK: - The watcher

    func testAnEditAndANewFileAreCommittedOnTheirOwn() async throws {
        let committed = expectation(description: "a commit")
        committed.assertForOverFulfill = false
        let auto = autoCommit(debounce: 0.4) { outcome in
            if case .committed = outcome { committed.fulfill() }
        }
        auto.start()
        defer { auto.stop() }
        XCTAssertTrue(auto.isRunning)
        try await Task.sleep(nanoseconds: 700_000_000)   // the stream is up

        try fixture.write("issues/tasks.md", "| ID | Title |\n| T1 | A task |\n", in: docs)
        try fixture.write("knowledge/new-topic.md", "# New topic\n", in: docs)
        await fulfillment(of: [committed], timeout: 20)

        // Both are in, whether one commit took them or two.
        for _ in 0..<50 where try fixture.git("status", "--porcelain", in: docs) != "" {
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertEqual(try fixture.git("status", "--porcelain", in: docs), "")
        XCTAssertEqual(try fixture.git("show", "project-docs:knowledge/new-topic.md"), "# New topic")
        XCTAssertTrue(try fixture.git("show", "project-docs:issues/tasks.md").contains("A task"))
        let new = try subjects().dropLast()   // all but the set up commit
        XCTAssertFalse(new.isEmpty)
        XCTAssertTrue(new.allSatisfy { $0.hasPrefix("docs: ") }, "\(new)")
        XCTAssertTrue(new.joined().contains("knowledge/new-topic.md"), "\(new)")
        // The code branch saw none of it.
        XCTAssertEqual(try fixture.git("status", "--porcelain"), "")
        XCTAssertEqual(try fixture.git("rev-list", "--count", "main"), "1")
    }

    func testStartCommitsWhatChangedWhileNobodyWatched() async throws {
        try fixture.write("knowledge/offline.md", "# Offline\n", in: docs)
        let committed = expectation(description: "a commit")
        let auto = autoCommit { outcome in
            if case .committed = outcome { committed.fulfill() }
        }
        auto.start()
        await fulfillment(of: [committed], timeout: 20)
        auto.stop()
        XCTAssertFalse(auto.isRunning)
        XCTAssertEqual(try subjects().first, "docs: knowledge/offline.md")
    }

    func testNothingIsCommittedAfterStop() async throws {
        // `start` runs one pass of its own, and a pass under way finishes after `stop`: wait for
        // it (not for a fixed time, which a busy machine outlasts), so it cannot see the late file.
        let started = expectation(description: "the pass start() runs")
        started.assertForOverFulfill = false
        let auto = autoCommit(debounce: 0.2) { _ in started.fulfill() }
        auto.start()
        await fulfillment(of: [started], timeout: 30)
        auto.stop()
        try fixture.write("knowledge/late.md", "# Late\n", in: docs)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(try subjects().count, 1)
    }

    // MARK: - One pass

    func testCommitMessageListsTheChangedPaths() async throws {
        try fixture.write("issues/tasks.md", "changed\n", in: docs)
        try fixture.write("knowledge/a.md", "# A\n", in: docs)
        let outcome = await autoCommit().commitNow()
        XCTAssertEqual(outcome, .committed(message: "docs: issues/tasks.md, knowledge/a.md", push: .noUpstream))
        XCTAssertEqual(try subjects().first, "docs: issues/tasks.md, knowledge/a.md")

        let again = await autoCommit().commitNow()
        XCTAssertEqual(again, .nothingToCommit)

        XCTAssertEqual(DocsAutoCommit.message(for: ["a", "b", "c", "d", "e"]), "docs: a, b, c (+2 more)")
    }

    func testADeletedFileIsCommitted() async throws {
        try FileManager.default.removeItem(at: docs.appendingPathComponent("issues/decisions.md"))
        let outcome = await autoCommit().commitNow()
        XCTAssertEqual(outcome, .committed(message: "docs: issues/decisions.md", push: .noUpstream))
        XCTAssertFalse(try fixture.git("ls-files", in: docs).contains("issues/decisions.md"))
    }

    func testBeforeCommitRunsOnlyWhenThereIsSomethingToCommit() async throws {
        let calls = Counter()
        let auto = autoCommit(beforeCommit: { folder in
            calls.increment()
            try? "# Index\n".write(to: folder.appendingPathComponent("knowledge/INDEX.md"), atomically: true, encoding: .utf8)
        })
        let idle = await auto.commitNow()
        XCTAssertEqual(idle, .nothingToCommit)
        XCTAssertEqual(calls.value, 0)

        try fixture.write("knowledge/a.md", "# A\n", in: docs)
        let outcome = await auto.commitNow()
        XCTAssertEqual(outcome, .committed(message: "docs: knowledge/INDEX.md, knowledge/a.md", push: .noUpstream))
        XCTAssertEqual(calls.value, 1)

        // The hook's own write does not start another round.
        let after = await auto.commitNow()
        XCTAssertEqual(after, .nothingToCommit)
        XCTAssertEqual(calls.value, 1)
    }

    func testPushesOnlyWhenTheBranchHasAnUpstream() async throws {
        let remote = fixture.root.appendingPathComponent("remote.git")
        try fixture.git("init", "-q", "--bare", remote.path, in: fixture.root)
        try fixture.git("remote", "add", "origin", remote.path)
        let auto = autoCommit()

        // No upstream: committed, not pushed.
        try fixture.write("knowledge/a.md", "# A\n", in: docs)
        let local = await auto.commitNow()
        XCTAssertEqual(local, .committed(message: "docs: knowledge/a.md", push: .noUpstream))
        XCTAssertNotEqual(fixture.run(["rev-parse", "--verify", "-q", "project-docs"], in: remote).status, 0)

        // With one: pushed.
        try fixture.git("push", "-q", "-u", "origin", "project-docs", in: docs)
        try fixture.write("knowledge/b.md", "# B\n", in: docs)
        let pushed = await auto.commitNow()
        XCTAssertEqual(pushed, .committed(message: "docs: knowledge/b.md", push: .pushed))
        XCTAssertEqual(try fixture.git("rev-parse", "project-docs", in: remote), try fixture.git("rev-parse", "project-docs"))

        // A push that fails is reported, never thrown; the commit stands.
        try FileManager.default.removeItem(at: remote)
        try fixture.write("knowledge/c.md", "# C\n", in: docs)
        let failed = await auto.commitNow()
        guard case .committed(message: "docs: knowledge/c.md", push: .failed(let reason)) = failed else { return XCTFail("\(failed)") }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertEqual(try subjects().first, "docs: knowledge/c.md")
    }

    func testHeldWhenTheFolderIsNotOnTheDocsBranch() async throws {
        try fixture.git("checkout", "-q", "--detach", in: docs)
        try fixture.write("knowledge/a.md", "# A\n", in: docs)
        let outcome = await autoCommit().commitNow()
        XCTAssertEqual(outcome, .held(.notOnDocsBranch))
        XCTAssertEqual(try subjects().count, 1)
    }

    func testConcurrentPassesDoNotCollide() async throws {
        try fixture.write("knowledge/a.md", "# A\n", in: docs)
        let auto = autoCommit()
        async let first = auto.commitNow()
        async let second = auto.commitNow()
        let outcomes = await [first, second]
        XCTAssertEqual(outcomes.filter { $0 == .nothingToCommit }.count, 1, "\(outcomes)")
        XCTAssertEqual(try subjects().count, 2)
    }

    /// Defence only: set up and migrate refuse a folder a branch tracks, but
    /// a branch made later can still add files there. Checked out in the main
    /// checkout, git writes its copy over the docs (the folder is excluded,
    /// so git treats those files as expendable).
    func testABranchThatTracksTheFolderIsNeverCommittedAndTheDocsComeBack() async throws {
        try fixture.write("features/x/feature.md", "# X\n\nv3, the real one\n", in: docs)
        try fixture.write("project.md", "# Project\n", in: docs)
        let auto = autoCommit()
        let first = await auto.commitNow()
        XCTAssertEqual(first, .committed(message: "docs: features/x/feature.md, project.md", push: .noUpstream))
        let tip = try fixture.git("rev-parse", "project-docs")

        // A code branch, made in its own worktree, that tracks a file at the same path.
        let worktree = fixture.root.appendingPathComponent("project-worktrees/rogue", isDirectory: true)
        try fixture.git("worktree", "add", "-q", "-b", "feature/rogue", worktree.path, "main")
        try fixture.write("project-docs/features/x/feature.md", "# X\n\nv2\n", in: worktree)
        try fixture.git("add", "-f", "project-docs", in: worktree)
        try fixture.git("commit", "-q", "-m", "feat: a copy of the docs", in: worktree)
        try fixture.git("worktree", "remove", "--force", worktree.path)

        // That branch writes its v2 into the folder.
        try fixture.git("checkout", "-q", "feature/rogue")
        XCTAssertEqual(fixture.read("project-docs/features/x/feature.md"), "# X\n\nv2\n")
        let held = await auto.commitNow()
        XCTAssertEqual(held, .held(.mainCheckoutTracksFolder))
        XCTAssertEqual(try fixture.git("rev-parse", "project-docs"), tip)

        // Back on the default branch git removes that copy; the docs are restored.
        try fixture.git("checkout", "-q", "main")
        XCTAssertFalse(fixture.exists("project-docs/features/x/feature.md"))
        let back = await auto.commitNow()
        XCTAssertEqual(back, .nothingToCommit)
        XCTAssertEqual(fixture.read("project-docs/features/x/feature.md"), "# X\n\nv3, the real one\n")
        XCTAssertEqual(fixture.read("project-docs/project.md"), "# Project\n")
        XCTAssertEqual(try fixture.git("status", "--porcelain", in: docs), "")
        XCTAssertEqual(try fixture.git("rev-parse", "project-docs"), tip)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
