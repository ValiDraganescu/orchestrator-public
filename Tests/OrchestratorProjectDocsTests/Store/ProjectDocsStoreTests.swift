import XCTest
import OrchestratorCore
@testable import OrchestratorProjectDocs

/// The store against a real repository: state, set up, migrate, the revision counter, the
/// auto-commit it owns.
@MainActor
final class ProjectDocsStoreTests: XCTestCase {
    override func setUp() async throws {
        // The store writes the folder an agent launch reads; a test never writes the operator's.
        AgentDocsFolders.useStorage(FileManager.default.temporaryDirectory.appendingPathComponent("orc-store-\(UUID().uuidString.prefix(8)).json"))
    }

    override func tearDown() async throws {
        AgentDocsFolders.useStorage(nil)
    }

    /// The operator presses Set up, then starts an agent: the launch has the docs folder.
    func testSetUpThroughTheStoreReachesTheAgentLaunch() async throws {
        let fixture = try GitFixture()
        let store = makeStore(fixture)
        let project = DocsProject(id: UUID(), mainCheckout: fixture.repo)

        await store.refreshNow(project)
        XCTAssertEqual(DocsStateCache.state(projectID: project.id), .notSetUp)
        XCTAssertNil(AgentDocsFolders.launchFolder(projectID: project.id))

        await store.setUp(project)
        XCTAssertNil(store.errors[project.id])
        XCTAssertEqual(AgentDocsFolders.launchFolder(projectID: project.id), fixture.docs.path)
        XCTAssertEqual(DocsStateCache.state(projectID: project.id), store.states[project.id])
        XCTAssertTrue(AgentDocsPrompt.block(docsFolder: fixture.docs.path).contains(fixture.docs.path))

        // Closing the project keeps the folder for its next launch; the docs going away clears it.
        store.forget(project.id)
        XCTAssertEqual(AgentDocsFolders.launchFolder(projectID: project.id), fixture.docs.path)
        _ = await fixture.checkout.git.run(["worktree", "remove", "--force", fixture.docs.path], in: fixture.repo)
        await store.refreshNow(project)
        XCTAssertNil(AgentDocsFolders.path(projectID: project.id))
    }

    private func makeStore(_ fixture: GitFixture, commits: Bool = false) -> ProjectDocsStore {
        ProjectDocsStore(checkout: fixture.checkout, settingsDirectory: fixture.root.appendingPathComponent("settings"),
                         commitsAutomatically: commits, commitDebounce: 0.2, reloadDebounce: 0.1, refreshesOnActivate: false)
    }

    private func wait(_ what: String, seconds: TimeInterval = 10, until condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(condition(), what)
    }

    func testSetUpMakesTheDocsReadyAndServable() async throws {
        let fixture = try GitFixture()
        let store = makeStore(fixture)
        let project = DocsProject(id: UUID(), mainCheckout: fixture.repo)

        XCTAssertNil(store.state(of: project.id))
        let first = await store.refreshNow(project)
        XCTAssertEqual(first, .notSetUp)
        XCTAssertEqual(store.states[project.id], .notSetUp)
        XCTAssertNil(store.pageRoots.root(of: project.id))
        XCTAssertEqual(store.folder(of: project.id), "project-docs")

        await store.setUp(project)
        XCTAssertNil(store.errors[project.id])
        XCTAssertNil(store.activity[project.id])
        guard case .ready(let docs) = store.states[project.id] else { return XCTFail("not ready: \(String(describing: store.states[project.id]))") }
        XCTAssertEqual(docs.path, fixture.docs.path)
        XCTAssertEqual(store.docs(of: project.id), docs)
        XCTAssertEqual(store.pageRoots.root(of: project.id), DocsPageRoot(mainCheckout: fixture.repo, docs: docs))
        XCTAssertEqual(store.pageURL(projectID: project.id, docsPath: "issues/tasks.md")?.path, "/project-docs/issues/tasks.md")
        XCTAssertTrue(store.navigation(for: project.id) === store.navigation(for: project.id), "one navigation per project")
        XCTAssertFalse(store.navigation(for: project.id) === store.navigation(for: UUID()))

        store.forget(project.id)
        XCTAssertNil(store.states[project.id])
        XCTAssertNil(store.pageRoots.root(of: project.id))
    }

    func testTheRevisionGoesUpWhenADocsFileChanges() async throws {
        let fixture = try GitFixture()
        let store = makeStore(fixture)
        let project = DocsProject(id: UUID(), mainCheckout: fixture.repo)
        await store.setUp(project)
        // Let the stream settle before the change it has to report.
        try await Task.sleep(nanoseconds: 600_000_000)
        let before = store.revision(of: project.id)
        XCTAssertGreaterThan(before, 0, "ready counts as a first revision")

        try fixture.write("knowledge/topic.md", "---\nsummary: A topic.\narea: test\n---\n# Topic\n", in: fixture.docs)
        await wait("the revision goes up after a write") { store.revision(of: project.id) > before }
    }

    func testTheStoreCommitsChangesAndRebuildsTheIndexFirst() async throws {
        let fixture = try GitFixture()
        let store = makeStore(fixture, commits: true)
        let project = DocsProject(id: UUID(), mainCheckout: fixture.repo)
        await store.setUp(project)
        try fixture.write("knowledge/topic.md", "---\nsummary: A topic.\narea: test\n---\n# Topic\n", in: fixture.docs)

        // The store's own pass (started with the watcher) may get there first; either way
        // the change is committed once this returns.
        let outcome = await store.commitNow(project.id)
        XCTAssertNotNil(outcome, "a ready project has its auto-commit")
        if case .failed(let reason) = outcome { XCTFail(reason) }
        XCTAssertTrue(try fixture.git("log", "--format=%s", in: fixture.docs).contains("knowledge/"))
        XCTAssertEqual(try fixture.git("status", "--porcelain", in: fixture.docs), "")
        let tracked = try fixture.git("ls-tree", "-r", "--name-only", "HEAD", in: fixture.docs)
        XCTAssertTrue(tracked.contains("knowledge/INDEX.md"), "the index is rebuilt before the commit: \(tracked)")
        XCTAssertTrue(fixture.read("knowledge/INDEX.md", in: fixture.docs)?.contains("topic.md") ?? false)
        await wait("the outcome is published") {
            if case .committed = store.outcomes[project.id] { return true }
            if case .nothingToCommit = store.outcomes[project.id] { return true }
            return false
        }
    }

    /// `docs_feature_claim` writes the owners file; the store hears it and moves the project's
    /// revision, so the Features list reads the owners again at once (nothing polls).
    func testAClaimOrAClearedOwnerMovesTheRevisionAtOnce() async throws {
        let fixture = try GitFixture()
        let store = makeStore(fixture)
        let project = DocsProject(id: UUID(), mainCheckout: fixture.repo)
        await store.setUp(project)
        let owners = FeatureOwners(directory: fixture.root.appendingPathComponent("owners"))
        // The watcher's own first events have passed.
        try await Task.sleep(nanoseconds: 600_000_000)

        var before = store.revision(of: project.id)
        owners.set(feature: "x", session: UUID(), project: project.id)
        await wait("a claim moves the revision", seconds: 2) { store.revision(of: project.id) > before }

        before = store.revision(of: project.id)
        owners.clear(feature: "x", project: project.id)
        await wait("a cleared owner moves the revision", seconds: 2) { store.revision(of: project.id) > before }

        // Another project's owners, or a claim that changes nothing, move nothing.
        before = store.revision(of: project.id)
        let session = UUID()
        owners.set(feature: "y", session: session, project: UUID())
        owners.set(feature: "z", session: session, project: project.id)
        await wait("the claim", seconds: 2) { store.revision(of: project.id) == before + 1 }
        owners.set(feature: "z", session: session, project: project.id)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(store.revision(of: project.id), before + 1)
    }

    /// The strip's data through the store: not published → Publish (a local bare remote) →
    /// pushed, and from then on the store's own commits are pushed.
    func testPublishThroughTheStoreThenCommitsArePushed() async throws {
        let fixture = try GitFixture()
        let remote = fixture.root.appendingPathComponent("remote.git")
        try fixture.git("init", "-q", "--bare", remote.path, in: fixture.root)
        let store = makeStore(fixture, commits: true)
        let project = DocsProject(id: UUID(), mainCheckout: fixture.repo)
        await store.setUp(project)
        await store.refreshSyncNow(project.id)
        XCTAssertEqual(store.syncState(of: project.id), .noRemote)

        try fixture.git("remote", "add", "origin", remote.path)
        await store.refreshSyncNow(project.id)
        XCTAssertEqual(store.syncState(of: project.id), .notPublished)
        // Nothing reached the remote without the operator's click.
        try fixture.write("knowledge/a.md", "---\nsummary: A.\narea: test\n---\n# A\n", in: fixture.docs)
        _ = await store.commitNow(project.id)
        XCTAssertNotEqual(fixture.run(["rev-parse", "--verify", "-q", "refs/heads/project-docs"], in: remote).status, 0)
        XCTAssertEqual(store.syncState(of: project.id), .notPublished)

        await store.publish(project.id)
        XCTAssertNil(store.publishErrors[project.id], store.publishErrors[project.id] ?? "")
        XCTAssertEqual(store.syncState(of: project.id), .pushed(upstream: "origin/project-docs"))
        XCTAssertEqual(try fixture.git("rev-parse", "refs/heads/project-docs", in: remote), try fixture.git("rev-parse", "refs/heads/project-docs"))
        XCTAssertNotNil(store.syncs[project.id]?.lastCommit)

        try fixture.write("knowledge/b.md", "---\nsummary: B.\narea: test\n---\n# B\n", in: fixture.docs)
        _ = await store.commitNow(project.id)
        XCTAssertEqual(try fixture.git("rev-parse", "refs/heads/project-docs", in: remote), try fixture.git("rev-parse", "refs/heads/project-docs"))
        XCTAssertEqual(store.syncState(of: project.id), .pushed(upstream: "origin/project-docs"))
        // Only the docs branch ever went out.
        XCTAssertEqual(try fixture.git("for-each-ref", "--format=%(refname)", in: remote), "refs/heads/project-docs")

        // The remote goes away: the commit stands, the strip says why the push failed.
        try FileManager.default.moveItem(at: remote, to: fixture.root.appendingPathComponent("gone.git"))
        try fixture.write("knowledge/c.md", "---\nsummary: C.\narea: test\n---\n# C\n", in: fixture.docs)
        _ = await store.commitNow(project.id)
        guard case .pushFailed(let reason) = store.syncState(of: project.id) else {
            return XCTFail("\(String(describing: store.syncState(of: project.id)))")
        }
        XCTAssertTrue(reason.contains("remote.git"), reason)
        // It comes back: the next pass pushes what waited, with nothing new to commit.
        try FileManager.default.moveItem(at: fixture.root.appendingPathComponent("gone.git"), to: remote)
        let retried = await store.commitNow(project.id)
        // The store's own background pass may have pushed first, leaving this one nothing to do.
        XCTAssertTrue(retried == .pushedPending(.pushed) || retried == .nothingToCommit, String(describing: retried))
        XCTAssertEqual(try fixture.git("rev-parse", "refs/heads/project-docs", in: remote), try fixture.git("rev-parse", "refs/heads/project-docs"))
        XCTAssertEqual(store.syncState(of: project.id), .pushed(upstream: "origin/project-docs"))
        XCTAssertNil(store.pushErrors[project.id])
    }

    /// After a migrate the store publishes what the code still says about docs/; a dismissal
    /// lasts until Check again.
    func testMigrateThroughTheStorePublishesTheLeftovers() async throws {
        let fixture = try GitFixture()
        try fixture.makeLegacyDocs()
        try fixture.write("CLAUDE.md", "# Project\n\n@docs/knowledge/INDEX.md\n")
        try fixture.write("src/read.mjs", "const text = readFileSync(\"docs/features/x/feature.md\", \"utf8\");\n")
        try fixture.commitCode("code that reads the docs")
        let store = makeStore(fixture)
        let project = DocsProject(id: UUID(), mainCheckout: fixture.repo, defaultBranch: "main")
        await store.migrate(project)
        XCTAssertNil(store.errors[project.id], store.errors[project.id] ?? "")
        await wait("the leftovers are published") { store.leftovers[project.id] != nil }
        let left = try XCTUnwrap(store.leftovers[project.id])
        XCTAssertEqual(left.readers.map(\.path), ["src/read.mjs"])
        XCTAssertEqual(left.imports, ["CLAUDE.md"])

        store.dismissLeftovers(project.id)
        XCTAssertNil(store.leftovers[project.id])
        await wait("the dismissal is saved") {
            DocsSettings.load(projectID: project.id, directory: fixture.root.appendingPathComponent("settings")).leftoversDismissed
        }
        // A second store (the next run of the app) keeps quiet…
        let next = makeStore(fixture)
        await next.refreshNow(project)
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertNil(next.leftovers[project.id])
        // …until the operator asks.
        await next.rescanLeftovers(project)
        XCTAssertEqual(next.leftovers[project.id]?.readers.map(\.path), ["src/read.mjs"])
    }

    func testMigrateMovesTheLegacyFolderAndPublishesWhatItDid() async throws {
        let fixture = try GitFixture()
        try fixture.makeLegacyDocs()
        let store = makeStore(fixture)
        let project = DocsProject(id: UUID(), mainCheckout: fixture.repo, defaultBranch: "main")

        let first = await store.refreshNow(project)
        XCTAssertEqual(first, .legacyFolderOnMain)

        await store.migrate(project)
        XCTAssertNil(store.errors[project.id], store.errors[project.id] ?? "")
        XCTAssertEqual(store.states[project.id], .ready(fixture.docs))
        let migration = try XCTUnwrap(store.migrations[project.id])
        XCTAssertEqual(migration.defaultBranch, "main")
        XCTAssertEqual(migration.removalCommit, try fixture.git("rev-parse", "HEAD"))
        XCTAssertTrue(fixture.exists("features/x/feature.md", in: fixture.docs))
        store.dismissMigration(project.id)
        XCTAssertNil(store.migrations[project.id])
    }

    func testARefusalIsPublishedAsItIsAndTouchesNothing() async throws {
        let fixture = try GitFixture()
        try fixture.makeLegacyDocs()
        try fixture.git("checkout", "-q", "-b", "feature")
        let store = makeStore(fixture)
        let project = DocsProject(id: UUID(), mainCheckout: fixture.repo, defaultBranch: "main")
        let before = try fixture.snapshot()

        await store.migrate(project)
        let expected = DocsCheckoutError.notOnDefaultBranch(current: "feature", defaultBranch: "main").errorDescription
        XCTAssertEqual(store.errors[project.id], expected)
        XCTAssertEqual(store.states[project.id], .legacyFolderOnMain)
        XCTAssertNil(store.migrations[project.id])
        XCTAssertNil(store.activity[project.id])
        XCTAssertEqual(try fixture.snapshot(), before)

        // Set up on a project that needs migrating refuses too, with the checkout's words.
        await store.setUp(project)
        XCTAssertEqual(store.errors[project.id], DocsCheckoutError.legacyFolder(folder: "docs", branch: "main").errorDescription)
        store.dismissError(project.id)
        XCTAssertNil(store.errors[project.id])
    }
}
