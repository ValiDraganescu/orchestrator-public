import XCTest
@testable import OrchestratorProjectDocs

final class DocsCheckoutTests: XCTestCase {
    private var fixture: GitFixture!

    override func setUpWithError() throws { fixture = try GitFixture() }
    override func tearDown() { fixture = nil }

    // MARK: - State

    func testStateOfAProjectWithoutDocs() async {
        let state = await fixture.checkout.state(mainCheckout: fixture.repo)
        XCTAssertEqual(state, .notSetUp)
    }

    func testStateOfAProjectWhoseDefaultBranchTracksTheFolder() async throws {
        try fixture.makeLegacyDocs()
        let state = await fixture.checkout.state(mainCheckout: fixture.repo)
        XCTAssertEqual(state, .legacyFolderOnMain)
        // Asked about another folder, the same project has no docs.
        let other = await fixture.checkout.state(mainCheckout: fixture.repo, legacyFolder: "handbook")
        XCTAssertEqual(other, .notSetUp)
    }

    func testStateIsReadyOnlyForAWorktreeOnTheDocsBranch() async throws {
        try await fixture.checkout.setUp(mainCheckout: fixture.repo)
        let ready = await fixture.checkout.state(mainCheckout: fixture.repo)
        XCTAssertEqual(ready, .ready(fixture.docs))

        // The same worktree on another branch is not the docs.
        try fixture.git("checkout", "-q", "-b", "elsewhere", in: fixture.docs)
        let moved = await fixture.checkout.state(mainCheckout: fixture.repo)
        XCTAssertEqual(moved, .notSetUp)
    }

    func testAnUntrackedFolderIsNotLegacy() async throws {
        try fixture.write("docs/notes.md", "untracked\n")
        let state = await fixture.checkout.state(mainCheckout: fixture.repo)
        XCTAssertEqual(state, .notSetUp)
    }

    // MARK: - Set up

    func testSetUpFromNothing() async throws {
        let docs = try await fixture.checkout.setUp(mainCheckout: fixture.repo)
        XCTAssertEqual(docs, fixture.docs)

        // An orphan branch with one commit, checked out at project-docs/.
        XCTAssertEqual(try fixture.git("rev-parse", "--abbrev-ref", "HEAD", in: docs), "project-docs")
        XCTAssertEqual(try fixture.git("rev-list", "--count", "refs/heads/project-docs"), "1")
        XCTAssertNotEqual(fixture.run(["merge-base", "main", "refs/heads/project-docs"], in: fixture.repo).status, 0)
        XCTAssertEqual(try fixture.git("log", "-1", "--format=%s", "refs/heads/project-docs"), "docs: set up project docs")

        // Seeded and committed.
        let tracked = Set(try fixture.git("ls-files", in: docs).split(separator: "\n").map(String.init))
        XCTAssertTrue(tracked.isSuperset(of: [
            ".gitignore", "features/.gitkeep", "knowledge/.gitkeep",
            "issues/tasks.md", "issues/tasks-archive.md", "issues/resolved-issues.md", "issues/decisions.md",
        ]), "\(tracked)")
        XCTAssertEqual(fixture.read(".gitignore", in: docs), "shots/\n.DS_Store\nThumbs.db\n*.swp\n")
        XCTAssertEqual(try fixture.git("status", "--porcelain", in: docs), "")

        // The code branches don't see the folder.
        XCTAssertEqual(try fixture.git("status", "--porcelain"), "")
        XCTAssertTrue(fixture.read(".git/info/exclude")?.contains("\n/project-docs/\n") == true)
        XCTAssertEqual(try fixture.git("rev-list", "--count", "main"), "1")
        XCTAssertEqual(try fixture.git("ls-tree", "--name-only", "main"), "src")
    }

    func testSetUpTwiceChangesNothing() async throws {
        try await fixture.checkout.setUp(mainCheckout: fixture.repo)
        let before = try fixture.snapshot()
        let docs = try await fixture.checkout.setUp(mainCheckout: fixture.repo)
        XCTAssertEqual(docs, fixture.docs)
        XCTAssertEqual(try fixture.snapshot(), before)
    }

    func testShotsAreIgnoredInTheDocs() async throws {
        let docs = try await fixture.checkout.setUp(mainCheckout: fixture.repo)
        try fixture.write("features/x/shots/a.png", "png\n", in: docs)
        XCTAssertEqual(try fixture.git("status", "--porcelain", in: docs), "")
    }

    func testSetUpWithoutTheOrphanFlag() async throws {
        var checkout = fixture.checkout
        checkout.usesOrphanFlag = false
        let docs = try await checkout.setUp(mainCheckout: fixture.repo)
        let state = await checkout.state(mainCheckout: fixture.repo)
        XCTAssertEqual(state, .ready(docs))
        XCTAssertNotEqual(fixture.run(["merge-base", "main", "refs/heads/project-docs"], in: fixture.repo).status, 0)
        XCTAssertTrue(fixture.exists("issues/tasks.md", in: docs))
        XCTAssertEqual(try fixture.git("status", "--porcelain", in: docs), "")
    }

    func testSetUpInANestedFolder() async throws {
        let docs = try await fixture.checkout.setUp(mainCheckout: fixture.repo, folder: "project/handbook")
        XCTAssertEqual(docs.path, fixture.repo.appendingPathComponent("project/handbook").path)
        let state = await fixture.checkout.state(mainCheckout: fixture.repo, folder: "project/handbook")
        XCTAssertEqual(state, .ready(docs))
        XCTAssertEqual(try fixture.git("status", "--porcelain"), "")
    }

    func testSetUpTracksTheBranchOnOrigin() async throws {
        // Someone set the docs up and pushed them.
        try await fixture.checkout.setUp(mainCheckout: fixture.repo)
        let remote = fixture.root.appendingPathComponent("remote.git")
        try fixture.git("init", "-q", "--bare", remote.path, in: fixture.root)
        try fixture.git("remote", "add", "origin", remote.path)
        try fixture.git("push", "-q", "origin", "main", "project-docs")

        // A fresh clone has `origin/project-docs` and no local branch.
        let clone = fixture.root.appendingPathComponent("clone", isDirectory: true)
        try fixture.git("clone", "-q", "-b", "main", remote.path, clone.path, in: fixture.root)
        try fixture.configure(clone)
        let before = await fixture.checkout.state(mainCheckout: clone)
        XCTAssertEqual(before, .notSetUp)

        let docs = try await fixture.checkout.setUp(mainCheckout: clone)
        XCTAssertEqual(try fixture.git("rev-parse", "--abbrev-ref", "project-docs@{u}", in: clone), "origin/project-docs")
        XCTAssertEqual(try fixture.git("rev-parse", "project-docs", in: clone),
                       try fixture.git("rev-parse", "project-docs"))
        XCTAssertTrue(fixture.exists("issues/tasks.md", in: docs))
        XCTAssertEqual(try fixture.git("status", "--porcelain", in: docs), "")
    }

    func testSetUpUsesAnExistingLocalBranch() async throws {
        try await fixture.checkout.setUp(mainCheckout: fixture.repo)
        let tip = try fixture.git("rev-parse", "project-docs")
        try fixture.git("worktree", "remove", "--force", fixture.docs.path)

        let docs = try await fixture.checkout.setUp(mainCheckout: fixture.repo)
        XCTAssertEqual(try fixture.git("rev-parse", "project-docs"), tip)
        XCTAssertTrue(fixture.exists("features/.gitkeep", in: docs))
    }

    func testSetUpRefusesWhenTheDefaultBranchTracksTheFolder() async throws {
        try fixture.makeLegacyDocs()
        let before = try fixture.snapshot()
        do {
            try await fixture.checkout.setUp(mainCheckout: fixture.repo)
            XCTFail("set up should refuse a legacy folder")
        } catch {
            XCTAssertEqual(error as? DocsCheckoutError, .legacyFolder(folder: "docs", branch: "main"))
        }
        XCTAssertEqual(try fixture.snapshot(), before)
    }

    func testSetUpRefusesAFolderThatAlreadyHoldsFiles() async throws {
        try fixture.write("project-docs/notes.md", "mine\n")
        let before = try fixture.snapshot()
        do {
            try await fixture.checkout.setUp(mainCheckout: fixture.repo)
            XCTFail("set up should refuse a folder with files")
        } catch {
            XCTAssertEqual(error as? DocsCheckoutError, .folderNotEmpty(fixture.docs.path))
        }
        XCTAssertEqual(try fixture.snapshot(), before)
    }

    /// This repository's shape: `docs/` holds ADRs and architecture notes, not project docs.
    func testADocsFolderWithOtherThingsIsNotLegacyAndSetUpLeavesItAlone() async throws {
        try fixture.write("docs/adr/0001-first.md", "# ADR 1\n")
        try fixture.write("docs/architecture/worktrees.md", "# Worktrees\n")
        try fixture.write("docs/features.md", "# Not a feature folder\n")
        try fixture.commit("docs: adr and architecture")
        let state = await fixture.checkout.state(mainCheckout: fixture.repo)
        XCTAssertEqual(state, .notSetUp)
        let tip = try fixture.git("rev-parse", "main")
        let before = fixture.files(in: fixture.legacy)

        let docs = try await fixture.checkout.setUp(mainCheckout: fixture.repo)
        XCTAssertEqual(docs, fixture.docs)
        let ready = await fixture.checkout.state(mainCheckout: fixture.repo)
        XCTAssertEqual(ready, .ready(fixture.docs))
        XCTAssertEqual(fixture.files(in: fixture.legacy), before)
        XCTAssertEqual(try fixture.git("rev-parse", "main"), tip)
        XCTAssertEqual(try fixture.git("status", "--porcelain"), "")
        XCTAssertTrue(try fixture.git("ls-files", "docs").contains("docs/adr/0001-first.md"))
    }

    func testOnlyFeatureFoldersAndTheKnowledgeIndexMarkLegacyDocs() async throws {
        try fixture.write("docs/knowledge/INDEX.md", "# Index\n")
        try fixture.commit("docs: knowledge index")
        let state = await fixture.checkout.state(mainCheckout: fixture.repo)
        XCTAssertEqual(state, .legacyFolderOnMain)
        XCTAssertTrue(DocsCheckout.isDocsMarker("docs/features/x/feature.md", legacyFolder: "docs"))
        XCTAssertFalse(DocsCheckout.isDocsMarker("docs/features/feature.md", legacyFolder: "docs"))
        XCTAssertFalse(DocsCheckout.isDocsMarker("docs/features/x/design/feature.md", legacyFolder: "docs"))
        XCTAssertFalse(DocsCheckout.isDocsMarker("docs/knowledge/topic.md", legacyFolder: "docs"))
        XCTAssertFalse(DocsCheckout.isDocsMarker("docs2/knowledge/INDEX.md", legacyFolder: "docs"))
    }

    func testSetUpRefusesAFolderALocalBranchTracks() async throws {
        try fixture.git("checkout", "-q", "-b", "feature/has-it")
        try fixture.write("project-docs/readme.md", "tracked by a code branch\n")
        try fixture.commit("feat: a folder of that name")
        try fixture.git("checkout", "-q", "main")
        let before = try fixture.snapshot()
        do {
            try await fixture.checkout.setUp(mainCheckout: fixture.repo)
            XCTFail("set up should refuse a folder a branch tracks")
        } catch let error as DocsCheckoutError {
            XCTAssertEqual(error, .folderTrackedByBranches(folder: "project-docs", branches: ["feature/has-it"]))
            XCTAssertTrue(error.errorDescription?.contains("feature/has-it") == true)
        }
        XCTAssertEqual(try fixture.snapshot(), before)
        // Another folder is fine.
        let docs = try await fixture.checkout.setUp(mainCheckout: fixture.repo, folder: "handbook")
        XCTAssertTrue(fixture.exists("issues/tasks.md", in: docs))
    }

    func testSetUpRefusesAFolderARemoteBranchTracks() async throws {
        let remote = fixture.root.appendingPathComponent("remote.git")
        try fixture.git("init", "-q", "--bare", "-b", "main", remote.path, in: fixture.root)
        try fixture.git("remote", "add", "origin", remote.path)
        try fixture.git("checkout", "-q", "-b", "feature/remote-only")
        try fixture.write("project-docs/readme.md", "tracked by a code branch\n")
        try fixture.commit("feat: a folder of that name")
        try fixture.git("push", "-q", "origin", "main", "feature/remote-only")
        try fixture.git("remote", "set-head", "origin", "main")
        try fixture.git("checkout", "-q", "main")
        try fixture.git("branch", "-q", "-D", "feature/remote-only")
        let before = try fixture.snapshot()
        do {
            try await fixture.checkout.setUp(mainCheckout: fixture.repo)
            XCTFail("set up should refuse a folder a remote branch tracks")
        } catch {
            XCTAssertEqual(error as? DocsCheckoutError,
                           .folderTrackedByBranches(folder: "project-docs", branches: ["origin/feature/remote-only"]))
        }
        XCTAssertEqual(try fixture.snapshot(), before)
    }

    func testSetUpOutsideARepositoryFails() async throws {
        let plain = fixture.root.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        do {
            try await fixture.checkout.setUp(mainCheckout: plain)
            XCTFail("set up should fail outside a repository")
        } catch {
            XCTAssertEqual(error as? DocsCheckoutError, .notAGitRepository(plain.path))
        }
    }

    // MARK: - Code worktrees

    func testAWorktreeFromTheDefaultBranchHasNoDocsFolder() async throws {
        try await fixture.checkout.setUp(mainCheckout: fixture.repo)
        let worktree = fixture.root.appendingPathComponent("project-worktrees/feature", isDirectory: true)
        try fixture.git("worktree", "add", "-q", "-b", "worktree/feature", worktree.path, "main")
        XCTAssertTrue(fixture.exists("src/main.txt", in: worktree))
        XCTAssertFalse(fixture.exists("project-docs", in: worktree))
        // And the docs are still where they were.
        let state = await fixture.checkout.state(mainCheckout: fixture.repo)
        XCTAssertEqual(state, .ready(fixture.docs))
    }

    func testDefaultBranchFollowsOriginHead() async throws {
        try fixture.git("branch", "-m", "main", "trunk")
        let remote = fixture.root.appendingPathComponent("remote.git")
        try fixture.git("init", "-q", "--bare", "-b", "trunk", remote.path, in: fixture.root)
        try fixture.git("remote", "add", "origin", remote.path)
        try fixture.git("push", "-q", "origin", "trunk")
        try fixture.git("remote", "set-head", "origin", "trunk")
        let branch = await fixture.checkout.defaultBranch(mainCheckout: fixture.repo)
        XCTAssertEqual(branch, "trunk")
    }
}
