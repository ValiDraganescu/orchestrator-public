import XCTest
@testable import OrchestratorProjectDocs

final class DocsMigrateTests: XCTestCase {
    private var fixture: GitFixture!

    override func setUpWithError() throws {
        fixture = try GitFixture()
        try fixture.makeLegacyDocs()
    }

    override func tearDown() { fixture = nil }

    // MARK: - The move

    func testMigrateKeepsTheHistory() async throws {
        try await fixture.checkout.migrate(mainCheckout: fixture.repo)
        // The feature file's two original commits, with their messages, on the docs branch.
        let log = try fixture.git("log", "--format=%s", "refs/heads/project-docs", "--", "features/x/feature.md")
        XCTAssertEqual(log.split(separator: "\n").map(String.init), ["feat: x, with its docs", "docs: start feature x"])
        // The branch holds the docs at its root and no code.
        let top = Set(try fixture.git("ls-tree", "--name-only", "project-docs").split(separator: "\n").map(String.init))
        XCTAssertEqual(top, [".gitignore", "app", "features", "issues", "knowledge", "project.md"])
        XCTAssertEqual(try fixture.git("show", "project-docs:features/x/feature.md"), "# X\n\nv2")
    }

    func testMigrateRemovesTheFolderFromTheDefaultBranchInOneCommit() async throws {
        let before = try fixture.git("rev-parse", "main")
        let migration = try await fixture.checkout.migrate(mainCheckout: fixture.repo)

        XCTAssertEqual(migration.defaultBranch, "main")
        XCTAssertEqual(migration.removalCommit, try fixture.git("rev-parse", "main"))
        XCTAssertEqual(try fixture.git("rev-parse", "main~1"), before)
        XCTAssertEqual(try fixture.git("ls-tree", "-r", "--name-only", "main"), "src/main.txt")
        // That commit only deletes files under docs/.
        let changes = try fixture.git("show", "--format=", "--name-status", "main").split(separator: "\n")
        XCTAssertEqual(changes.count, 5)
        XCTAssertTrue(changes.allSatisfy { $0.hasPrefix("D\tdocs/") }, "\(changes)")

        // The docs are a worktree at project-docs/, docs/ is gone, the main checkout is clean.
        XCTAssertFalse(fixture.exists("docs"))
        XCTAssertTrue(fixture.read(".git/info/exclude")?.contains("\n/project-docs/\n") == true)
        XCTAssertFalse(fixture.read(".git/info/exclude")?.contains("/docs/") == true)
        XCTAssertEqual(migration.docs, fixture.docs)
        let state = await fixture.checkout.state(mainCheckout: fixture.repo)
        XCTAssertEqual(state, .ready(fixture.docs))
        XCTAssertEqual(try fixture.git("status", "--porcelain"), "")
        XCTAssertEqual(fixture.read("project-docs/features/x/feature.md"), "# X\n\nv2\n")
        XCTAssertEqual(fixture.read("project-docs/project.md"), "# Project\n")
    }

    func testMigrateKeepsUntrackedFiles() async throws {
        let migration = try await fixture.checkout.migrate(mainCheckout: fixture.repo)
        XCTAssertNil(migration.leftAside)
        XCTAssertEqual(fixture.read("project-docs/features/x/shots/a.png"), "not really a png\n")
        XCTAssertEqual(fixture.read("project-docs/scratch.txt"), "untracked note\n")
        XCTAssertFalse(fixture.exists("docs"))
        // shots/ is ignored on the docs branch; the note is simply untracked.
        XCTAssertEqual(try fixture.git("status", "--porcelain", in: fixture.docs), "?? scratch.txt")
        // Nothing was left behind in the git directory.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.repo.appendingPathComponent(".git").path)
            .filter { $0.hasPrefix("orc-docs-aside") }
        XCTAssertEqual(leftovers, [])
    }

    func testMigrateLeavesOtherStagedWorkStaged() async throws {
        try fixture.write("src/new.txt", "work in progress\n")
        try fixture.git("add", "src/new.txt")
        try await fixture.checkout.migrate(mainCheckout: fixture.repo)
        XCTAssertEqual(try fixture.git("status", "--porcelain"), "A  src/new.txt")
        XCTAssertFalse(try fixture.git("show", "--format=", "--name-only", "main").contains("src/new.txt"))
    }

    func testMigrateNeverPushes() async throws {
        let remote = fixture.root.appendingPathComponent("remote.git")
        try fixture.git("init", "-q", "--bare", remote.path, in: fixture.root)
        try fixture.git("remote", "add", "origin", remote.path)
        try fixture.git("push", "-q", "-u", "origin", "main")
        let pushed = try fixture.git("rev-parse", "origin/main")

        try await fixture.checkout.migrate(mainCheckout: fixture.repo)
        XCTAssertEqual(try fixture.git("rev-parse", "main", in: remote), pushed)
        XCTAssertNotEqual(fixture.run(["rev-parse", "--verify", "-q", "project-docs"], in: remote).status, 0)
    }

    func testSwitchingTheMainCheckoutToAnotherBranchLeavesTheDocsIntact() async throws {
        try await fixture.checkout.migrate(mainCheckout: fixture.repo)
        try fixture.write("features/x/feature.md", "# X\n\nv3\n", in: fixture.docs)
        try fixture.commit("docs: v3", in: fixture.docs)

        try fixture.git("checkout", "-q", "-b", "feature/next")
        try fixture.write("src/next.txt", "next\n")
        try fixture.commit("feat: next")
        try fixture.git("checkout", "-q", "main")
        try fixture.git("checkout", "-q", "feature/next")

        XCTAssertEqual(fixture.read("project-docs/features/x/feature.md"), "# X\n\nv3\n")
        XCTAssertEqual(fixture.read("project-docs/features/x/shots/a.png"), "not really a png\n")
        XCTAssertEqual(try fixture.git("status", "--porcelain", "--untracked-files=no", in: fixture.docs), "")
        let state = await fixture.checkout.state(mainCheckout: fixture.repo)
        XCTAssertEqual(state, .ready(fixture.docs))
    }

    func testMigrateNamesTheBranchesThatStillCarryTheFolder() async throws {
        try fixture.git("branch", "feature/old")
        let migration = try await fixture.checkout.migrate(mainCheckout: fixture.repo)
        XCTAssertEqual(migration.branchesStillTracking, ["feature/old"])
    }

    /// The point of the separate folder: a branch from before the migration
    /// still tracks docs/, and checking it out cannot reach project-docs/.
    func testCheckingOutAPreMigrationBranchLeavesTheDocsByteIdenticalAndAutoCommitGoesOn() async throws {
        try fixture.git("branch", "feature/old")
        try await fixture.checkout.migrate(mainCheckout: fixture.repo)
        let auto = DocsAutoCommit(mainCheckout: fixture.repo, git: fixture.checkout.git)
        try fixture.write("features/x/feature.md", "# X\n\nv3, written after the migration\n", in: fixture.docs)
        let first = await auto.commitNow()
        XCTAssertEqual(first, .committed(message: "docs: features/x/feature.md, scratch.txt", push: .noUpstream))
        let before = fixture.files(in: fixture.docs)
        XCTAssertFalse(before.isEmpty)

        // The old branch brings its copy back, at docs/ only.
        try fixture.git("checkout", "-q", "feature/old")
        XCTAssertEqual(fixture.read("docs/features/x/feature.md"), "# X\n\nv2\n")
        XCTAssertEqual(fixture.files(in: fixture.docs), before)
        let state = await fixture.checkout.state(mainCheckout: fixture.repo)
        XCTAssertEqual(state, .ready(fixture.docs))

        // Auto-commit is not held while that branch is checked out.
        try fixture.write("knowledge/during.md", "# During\n", in: fixture.docs)
        let during = await auto.commitNow()
        XCTAssertEqual(during, .committed(message: "docs: knowledge/during.md", push: .noUpstream))

        // And back: git removes docs/ again, project-docs/ is as it was plus the new file.
        let onOldBranch = fixture.files(in: fixture.docs)
        try fixture.git("checkout", "-q", "main")
        XCTAssertFalse(fixture.exists("docs"))
        XCTAssertEqual(fixture.files(in: fixture.docs), onOldBranch)
        let after = await auto.commitNow()
        XCTAssertEqual(after, .nothingToCommit)
        XCTAssertEqual(try fixture.git("status", "--porcelain", in: fixture.docs), "")
    }

    func testMigrateCopiesTheSupervisorProfileWhenTheDocsHaveNone() async throws {
        try fixture.git("rm", "-q", "docs/project.md")
        try fixture.write(".claude/skills/supervisor/project.md", "# Supervisor profile\n")
        try fixture.git("add", ".claude")
        try fixture.git("commit", "-q", "-m", "chore: profile in the skill")
        try await fixture.checkout.migrate(mainCheckout: fixture.repo)
        XCTAssertEqual(try fixture.git("show", "project-docs:project.md"), "# Supervisor profile")
        XCTAssertEqual(try fixture.git("log", "-1", "--format=%s", "refs/heads/project-docs", "--", "project.md"), "docs: set up project docs")
        // The skill's copy stays where it is.
        XCTAssertEqual(fixture.read(".claude/skills/supervisor/project.md"), "# Supervisor profile\n")
    }

    func testMigrateKeepsTheDocsOwnProfile() async throws {
        try fixture.write(".claude/skills/supervisor/project.md", "# Supervisor profile\n")
        try fixture.git("add", ".claude")
        try fixture.git("commit", "-q", "-m", "chore: profile in the skill")
        try await fixture.checkout.migrate(mainCheckout: fixture.repo)
        XCTAssertEqual(fixture.read("project-docs/project.md"), "# Project\n")
    }

    func testRefusesWhenABranchTracksTheDestination() async throws {
        try fixture.git("checkout", "-q", "-b", "feature/has-it")
        try fixture.write("project-docs/readme.md", "tracked by a code branch\n")
        try fixture.git("add", "project-docs/readme.md")
        try fixture.git("commit", "-q", "-m", "feat: a folder of that name")
        try fixture.git("checkout", "-q", "main")
        try await assertRefuses(.folderTrackedByBranches(folder: "project-docs", branches: ["feature/has-it"]))
    }

    // MARK: - Refusals leave the repository as it was

    private func assertRefuses(_ expected: DocsCheckoutError, file: StaticString = #filePath, line: UInt = #line) async throws {
        let before = try fixture.snapshot()
        do {
            try await fixture.checkout.migrate(mainCheckout: fixture.repo)
            XCTFail("migrate should have refused", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? DocsCheckoutError, expected, file: file, line: line)
            XCTAssertNotNil((error as? DocsCheckoutError)?.errorDescription, file: file, line: line)
        }
        XCTAssertEqual(try fixture.snapshot(), before, file: file, line: line)
    }

    func testRefusesWhenTheMainCheckoutIsNotOnTheDefaultBranch() async throws {
        try fixture.git("checkout", "-q", "-b", "feature/y")
        try await assertRefuses(.notOnDefaultBranch(current: "feature/y", defaultBranch: "main"))
    }

    func testRefusesOnADetachedHead() async throws {
        try fixture.git("checkout", "-q", "--detach")
        try await assertRefuses(.notOnDefaultBranch(current: nil, defaultBranch: "main"))
    }

    func testRefusesWhenTheFolderHasUncommittedChanges() async throws {
        try fixture.write("docs/features/x/feature.md", "# X\n\nedited, not committed\n")
        try fixture.write("docs/knowledge/staged.md", "# Staged\n")
        try fixture.git("add", "docs/knowledge/staged.md")
        try await assertRefuses(.uncommittedChanges(["docs/features/x/feature.md", "docs/knowledge/staged.md"]))
    }

    func testRefusesWhenTheDocsBranchExists() async throws {
        try fixture.git("branch", "project-docs")
        try await assertRefuses(.branchExists("project-docs"))
    }

    func testRefusesWhenTheFolderTracksFilesThatAreNotDocs() async throws {
        try fixture.write("docs/README.md", "# Docs\n")
        try fixture.write("docs/architecture/overview.md", "# Overview\n")
        try fixture.git("add", "docs/README.md", "docs/architecture/overview.md")
        try fixture.git("commit", "-q", "-m", "docs: architecture")
        let before = try fixture.snapshot()
        do {
            try await fixture.checkout.migrate(mainCheckout: fixture.repo)
            XCTFail("migrate should have refused")
        } catch let error as DocsCheckoutError {
            XCTAssertEqual(error, .unexpectedFiles(["README.md", "architecture/overview.md"]))
            // The message lists them.
            XCTAssertTrue(error.errorDescription?.contains("architecture/overview.md") == true)
        }
        XCTAssertEqual(try fixture.snapshot(), before)
    }

    func testRefusesWhenNothingIsTracked() async throws {
        let before = try fixture.snapshot()
        do {
            _ = try await fixture.checkout.migrate(mainCheckout: fixture.repo, legacyFolder: "handbook")
            XCTFail("migrate should have refused")
        } catch {
            XCTAssertEqual(error as? DocsCheckoutError, .nothingToMigrate(folder: "handbook", branch: "main"))
        }
        XCTAssertEqual(try fixture.snapshot(), before)
    }

    func testAFailedRemovalCommitPutsTheTreeBack() async throws {
        // The repository's own pre-commit hook rejects the commit.
        let hook = fixture.repo.appendingPathComponent(".git/hooks/pre-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho 'hook says no' >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try fixture.write("src/new.txt", "work in progress\n")
        try fixture.git("add", "src/new.txt")

        let before = try fixture.snapshot()
        do {
            try await fixture.checkout.migrate(mainCheckout: fixture.repo)
            XCTFail("migrate should have failed")
        } catch let error as DocsCheckoutError {
            guard case .gitFailed(_, let detail) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(detail.contains("hook says no"), detail)
        }
        XCTAssertEqual(try fixture.snapshot(), before)
        let state = await fixture.checkout.state(mainCheckout: fixture.repo)
        XCTAssertEqual(state, .legacyFolderOnMain)
    }

    // MARK: - Parsing

    func testUnexpectedFiles() {
        let tracked = ["docs/project.md", "docs/features/a/feature.md", "docs/app/page.css", "docs/issues/tasks.md",
                       "docs/knowledge/a.md", "docs/notes.md", "docs/adr/0001.md", "docs/features.md"]
        XCTAssertEqual(DocsCheckout.unexpectedFiles(tracked, folder: "docs"), ["notes.md", "adr/0001.md", "features.md"])
    }

    func testChangedPathsSkipsUntrackedAndRenameSources() {
        let status = " M docs/a.md\0R  docs/new.md\0docs/old.md\0?? docs/shots/\0D  docs/gone.md\0"
        XCTAssertEqual(DocsCheckout.changedPaths(porcelainZ: status), ["docs/a.md", "docs/new.md", "docs/gone.md"])
    }
}
