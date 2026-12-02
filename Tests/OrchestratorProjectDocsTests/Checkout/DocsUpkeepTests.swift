import XCTest
@testable import OrchestratorProjectDocs

/// What a commit pass keeps right on its own: the ignore lines, droppings an older commit
/// tracked, an index written by an older tool. Real git in temp repos.
final class DocsUpkeepTests: XCTestCase {
    private var fixture: GitFixture!
    private var docs: URL { fixture.docs }

    override func setUp() async throws {
        fixture = try GitFixture()
        try await fixture.checkout.setUp(mainCheckout: fixture.repo)
    }

    override func tearDown() { fixture = nil }

    private func autoCommit(index: Bool = false) -> DocsAutoCommit {
        DocsAutoCommit(mainCheckout: fixture.repo, git: fixture.checkout.git,
                       upkeep: index ? { docs in try? KnowledgeBase(docs: docs).writeIndex() } : nil)
    }

    private func tracked() throws -> Set<String> {
        Set(try fixture.git("ls-files", in: docs).split(separator: "\n").map(String.init))
    }

    // MARK: - 1: OS and editor droppings

    func testDroppingsAreNeverCommitted() async throws {
        try fixture.write(".DS_Store", "finder\n", in: docs)
        try fixture.write("features/x/.DS_Store", "finder\n", in: docs)
        try fixture.write("knowledge/Thumbs.db", "windows\n", in: docs)
        try fixture.write("knowledge/.a.md.swp", "vim\n", in: docs)
        let idle = await autoCommit().commitNow()
        XCTAssertEqual(idle, .nothingToCommit)

        try fixture.write("knowledge/a.md", "# A\n", in: docs)
        let outcome = await autoCommit().commitNow()
        XCTAssertEqual(outcome, .committed(message: "docs: knowledge/a.md", push: .noUpstream))
        let files = try tracked()
        XCTAssertTrue(files.isDisjoint(with: [".DS_Store", "features/x/.DS_Store", "knowledge/Thumbs.db", "knowledge/.a.md.swp"]), "\(files)")
    }

    /// A checkout an older app set up: `.gitignore` has `shots/` only (plus the operator's own
    /// line), and a commit tracked `.DS_Store`. The next pass adds the lines and untracks the
    /// file in one commit, on its own; the file stays on disk.
    func testAnOlderCheckoutGetsTheIgnoreLinesAndItsDSStoreUntracked() async throws {
        try fixture.write(".gitignore", "shots/\nnotes.local", in: docs)
        try fixture.write(".DS_Store", "finder\n", in: docs)
        try fixture.write("features/x/.DS_Store", "finder\n", in: docs)
        try fixture.write("knowledge/INDEX.md", "# Index\n", in: docs)
        try fixture.git("add", "-A", "-f", in: docs)
        try fixture.git("commit", "-q", "-m", "docs: .DS_Store, knowledge/INDEX.md", in: docs)
        XCTAssertTrue(try tracked().contains(".DS_Store"))

        let outcome = await autoCommit().commitNow()
        XCTAssertEqual(outcome, .committed(message: "docs: .DS_Store, .gitignore, features/x/.DS_Store", push: .noUpstream))
        XCTAssertEqual(fixture.read(".gitignore", in: docs), "shots/\nnotes.local\n.DS_Store\nThumbs.db\n*.swp\n")
        let files = try tracked()
        XCTAssertFalse(files.contains(".DS_Store") || files.contains("features/x/.DS_Store"), "\(files)")
        XCTAssertTrue(fixture.exists(".DS_Store", in: docs), "untracked, not deleted")
        XCTAssertTrue(fixture.exists("features/x/.DS_Store", in: docs))
        XCTAssertEqual(try fixture.git("status", "--porcelain", in: docs), "")

        // Finder rewrites it: nothing to commit, for good.
        try fixture.write(".DS_Store", "finder again\n", in: docs)
        let after = await autoCommit().commitNow()
        XCTAssertEqual(after, .nothingToCommit)
    }

    // MARK: - 5: the index header

    /// A ready project whose INDEX.md the old Node tool wrote: the pass rewrites it and
    /// commits it with nothing else changed, once.
    func testAnIndexWithTheOldHeaderIsRewrittenAndCommittedOnItsOwn() async throws {
        try fixture.write("knowledge/topic.md", knowledgeText("Topic"), in: docs)
        let base = KnowledgeBase(docs: docs)
        let old = KnowledgeBase.renderIndex(base.documents(), folder: base.folderLabel, legacyHeader: true)
        try fixture.write("knowledge/INDEX.md", old, in: docs)
        try fixture.commit("docs: knowledge", in: docs)
        XCTAssertEqual(try fixture.git("status", "--porcelain", in: docs), "")
        // In the meantime it is no Problem.
        XCTAssertTrue(base.check().isClean, "\(base.check().problems.map(\.line))")

        let auto = autoCommit(index: true)
        let outcome = await auto.commitNow()
        XCTAssertEqual(outcome, .committed(message: "docs: knowledge/INDEX.md", push: .noUpstream))
        let index = try XCTUnwrap(fixture.read("knowledge/INDEX.md", in: docs))
        XCTAssertTrue(index.contains("- [Topic](topic.md): S."))
        XCTAssertTrue(base.check().isClean)

        let again = await auto.commitNow()
        XCTAssertEqual(again, .nothingToCommit)
    }

    // MARK: - 2: sync status and Publish

    func testStatusAndPublishToALocalBareRemote() async throws {
        let sync = DocsSync(git: fixture.checkout.git)
        var status = await sync.status(docs: docs)
        XCTAssertEqual(status.remote, .noRemote)
        XCTAssertEqual(status.lastCommit?.subject, "docs: set up project docs")
        XCTAssertEqual(status.lastCommit?.hash, try fixture.git("rev-parse", "refs/heads/project-docs"))
        XCTAssertLessThan(abs(try XCTUnwrap(status.lastCommit).date.timeIntervalSinceNow), 120)

        // Publish without a remote: git's own words, nothing changed.
        let noRemote = await sync.publish(docs: docs)
        let refused = try XCTUnwrap(noRemote)
        XCTAssertTrue(refused.contains("origin"), refused)

        let remote = fixture.root.appendingPathComponent("remote.git")
        try fixture.git("init", "-q", "--bare", remote.path, in: fixture.root)
        try fixture.git("remote", "add", "origin", remote.path)
        status = await sync.status(docs: docs)
        XCTAssertEqual(status.remote, .notPublished)

        let failure = await sync.publish(docs: docs)
        XCTAssertNil(failure, failure ?? "")
        status = await sync.status(docs: docs)
        XCTAssertEqual(status.remote, .published(upstream: "origin/project-docs", ahead: 0))
        XCTAssertEqual(try fixture.git("rev-parse", "refs/heads/project-docs", in: remote), try fixture.git("rev-parse", "refs/heads/project-docs"))
        // The default branch was not pushed.
        XCTAssertNotEqual(fixture.run(["rev-parse", "--verify", "-q", "refs/heads/main"], in: remote).status, 0)

        // A commit made without a push: ahead by one; the next pass sends it.
        try fixture.write("knowledge/a.md", "# A\n", in: docs)
        try fixture.commit("docs: by hand", in: docs)
        status = await sync.status(docs: docs)
        XCTAssertEqual(status.remote, .published(upstream: "origin/project-docs", ahead: 1))
        let pending = await autoCommit().commitNow()
        XCTAssertEqual(pending, .pushedPending(.pushed))
        status = await sync.status(docs: docs)
        XCTAssertEqual(status.remote, .published(upstream: "origin/project-docs", ahead: 0))
    }

    /// Publish never forces: a remote branch with other history refuses, in git's words.
    func testPublishIsNeverForced() async throws {
        let remote = fixture.root.appendingPathComponent("remote.git")
        try fixture.git("init", "-q", "--bare", remote.path, in: fixture.root)
        try fixture.git("remote", "add", "origin", remote.path)
        // Someone else's project-docs is already there.
        try fixture.git("push", "-q", "origin", "main:refs/heads/project-docs")
        let theirs = try fixture.git("rev-parse", "refs/heads/project-docs", in: remote)

        let rejected = await DocsSync(git: fixture.checkout.git).publish(docs: docs)
        let failure = try XCTUnwrap(rejected)
        XCTAssertTrue(failure.contains("rejected") || failure.contains("fetch first") || failure.contains("non-fast-forward"), failure)
        XCTAssertEqual(try fixture.git("rev-parse", "refs/heads/project-docs", in: remote), theirs)
    }

    func testTheStripsStateFromStatusAndOutcome() {
        let commit = DocsSyncStatus.Commit(hash: "abc", date: Date(), subject: "docs: x")
        func state(_ remote: DocsSyncStatus.Remote, _ outcome: DocsAutoCommit.Outcome? = nil, pushError: String? = nil) -> DocsSyncState? {
            DocsSyncState.make(status: .init(lastCommit: commit, remote: remote), outcome: outcome, pushError: pushError)
        }
        XCTAssertNil(DocsSyncState.make(status: nil, outcome: .nothingToCommit, pushError: nil))
        XCTAssertEqual(state(.noRemote), .noRemote)
        XCTAssertEqual(state(.notPublished, .committed(message: "m", push: .noUpstream)), .notPublished)
        XCTAssertEqual(state(.published(upstream: "origin/project-docs", ahead: 0)), .pushed(upstream: "origin/project-docs"))
        XCTAssertEqual(state(.published(upstream: "origin/project-docs", ahead: 2)), .waiting(ahead: 2, upstream: "origin/project-docs"))
        XCTAssertEqual(state(.published(upstream: "origin/project-docs", ahead: 2), pushError: "fatal: no"), .pushFailed("fatal: no"))
        // A stale error with nothing waiting is not shown.
        XCTAssertEqual(state(.published(upstream: "origin/project-docs", ahead: 0), pushError: "fatal: no"), .pushed(upstream: "origin/project-docs"))
        XCTAssertEqual(state(.notPublished, .held(.mainCheckoutTracksFolder)), .held(.mainCheckoutTracksFolder))
        XCTAssertEqual(DocsSyncState.make(status: nil, outcome: .failed("git add: no"), pushError: nil), .commitFailed("git add: no"))
    }
}
