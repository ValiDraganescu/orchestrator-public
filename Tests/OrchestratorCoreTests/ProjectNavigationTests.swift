import XCTest
@testable import OrchestratorCore

/// Per-project navigation (selection, worktree scope, Files mode): its
/// `state.json` encoding, the scope membership rules, and the
/// `git worktree list` parser behind the worktree picker.
@MainActor
final class ProjectNavigationTests: XCTestCase {

    private func roundTrip(_ nav: ProjectNavigation) throws -> ProjectNavigation {
        try JSONDecoder().decode(ProjectNavigation.self, from: JSONEncoder().encode(nav))
    }

    func testEveryShapeRoundTrips() throws {
        let id = UUID()
        let cases: [ProjectNavigation] = [
            ProjectNavigation(),
            ProjectNavigation(selection: .session(id), worktreeScope: .worktree(path: "/wt/nav")),
            ProjectNavigation(selection: .runConfig("dev"), worktreeScope: .main),
            ProjectNavigation(selection: .systemPrompt),
            ProjectNavigation(selection: .security),
            ProjectNavigation(selection: .session(id), worktreeScope: .main,
                              lastAgents: [.main: id, .worktree(path: "/wt/a b"): UUID()]),
        ]
        for nav in cases {
            XCTAssertEqual(try roundTrip(nav), nav)
        }
    }

    func testUnknownOrMalformedValuesDegradeInsteadOfThrowing() throws {
        // A newer build's selection kind, a non-UUID session, a scope
        // missing its path, a wrong type: each falls back to its default
        // so the rest of state.json still loads.
        let json = #"{"selection":"kanbanCard","selectionValue":"x","scope":"worktree","showsFiles":"yes"}"#
        let nav = try JSONDecoder().decode(ProjectNavigation.self, from: Data(json.utf8))
        XCTAssertEqual(nav, ProjectNavigation())

        let badSession = #"{"selection":"session","selectionValue":"not-a-uuid","scope":"main"}"#
        let nav2 = try JSONDecoder().decode(ProjectNavigation.self, from: Data(badSession.utf8))
        XCTAssertNil(nav2.selection)
        XCTAssertEqual(nav2.worktreeScope, .main)
    }

    func testSecuritySelectionIsAdditive() throws {
        // Project ▸ Library ▸ Security: written as a plain kind, read back
        // as itself, and an older build's decoder (which never knew it)
        // would have degraded it to no selection, as `kanbanCard` does above.
        let nav = ProjectNavigation(selection: .security, worktreeScope: .worktree(path: "/wt/sec"))
        let data = try JSONEncoder().encode(nav)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["selection"] as? String, "security")
        XCTAssertNil(json["selectionValue"])
        XCTAssertEqual(try roundTrip(nav), nav)
        let hand = try JSONDecoder().decode(ProjectNavigation.self, from: Data(#"{"selection":"security"}"#.utf8))
        XCTAssertEqual(hand.selection, .security)
        XCTAssertEqual(hand.worktreeScope, .main)
    }

    func testAnOldDocsSelectionOpensAsADocsPage() throws {
        // A docs page was a selection before it moved beside the terminal
        // (2026-11-20): the old kind decodes into `docsPage`, no selection.
        for (name, page) in [("features", DocsPage.features), ("knowledge", .knowledge), ("issues", .issues),
                             ("projectTree", .projectTree)] {
            let nav = try JSONDecoder().decode(ProjectNavigation.self, from: Data(#"{"selection":"\#(name)"}"#.utf8))
            XCTAssertNil(nav.selection)
            XCTAssertEqual(nav.docsPage, page)
            XCTAssertEqual(try roundTrip(nav), nav)
        }
    }

    func testTheRemovedVideoStudioSelectionReadsAsNoSelection() throws {
        let nav = try JSONDecoder().decode(ProjectNavigation.self, from: Data(#"{"selection":"videoStudio","scope":"main"}"#.utf8))
        XCTAssertNil(nav.selection)
        XCTAssertEqual(nav.worktreeScope, .main)
    }

    func testTheRemovedAllScopeReadsAsMain() throws {
        // Written before All worktrees went away: no scope key, and an
        // "all" entry in lastAgents.
        let json = #"{"lastAgents":{"all":"\#(UUID().uuidString)"}}"#
        let nav = try JSONDecoder().decode(ProjectNavigation.self, from: Data(json.utf8))
        XCTAssertEqual(nav.worktreeScope, .main)
        XCTAssertTrue(nav.lastAgents.isEmpty)
    }

    func testWorktreeOrderPutsDraggedTabsFirstAndKeepsTheRest() {
        XCTAssertEqual(RootProject.ordered(["/a", "/b", "/c", "/d"], by: ["/c", "/gone", "/a"]),
                       ["/c", "/a", "/b", "/d"])
        XCTAssertEqual(RootProject.ordered(["/a", "/b"], by: []), ["/a", "/b"])
    }

    @MainActor
    func testDraggingSessionTabsKeepsTheSlotsOfTabsNotShown() {
        let root = RootProject(cwd: "/repo", defaultBranch: nil)
        // a1 belongs to another checkout: shown are a2, t1, run:x.
        root.sessionTabOrder = ["a1", "a2", "t1", "run:x"]
        root.reorderSessionTabs(visible: ["a2", "t1", "run:x"], to: ["run:x", "a2", "t1"])
        XCTAssertEqual(root.sessionTabOrder, ["a1", "run:x", "a2", "t1"])
        XCTAssertEqual(root.orderedSessionTabIDs(["a2", "t1", "run:x", "new"]), ["run:x", "a2", "t1", "new"])
    }

    @MainActor
    func testTheFirstSessionTabDragRecordsEveryShownTab() {
        let root = RootProject(cwd: "/repo", defaultBranch: nil)
        root.reorderSessionTabs(visible: ["a", "b", "c"], to: ["c", "a", "b"])
        XCTAssertEqual(root.sessionTabOrder, ["c", "a", "b"])
    }

    func testRootWithoutNavigationStillDecodes() throws {
        // A state.json written before the field existed.
        let json = #"{"id":"\#(UUID().uuidString)","cwd":"/repo","children":[]}"#
        let root = try JSONDecoder().decode(PersistedRootV5.self, from: Data(json.utf8))
        XCTAssertNil(root.navigation)
    }

    func testContentSplitRoundTripsAndDefaultsToBothShowing() throws {
        var nav = ProjectNavigation()
        nav.collapsedPane = .terminal
        nav.filesFraction = 0.35
        let decoded = try JSONDecoder().decode(ProjectNavigation.self, from: JSONEncoder().encode(nav))
        XCTAssertEqual(decoded.collapsedPane, .terminal)
        XCTAssertEqual(decoded.filesFraction, 0.35)

        let old = try JSONDecoder().decode(ProjectNavigation.self, from: Data(#"{"showsFiles":true}"#.utf8))
        XCTAssertNil(old.collapsedPane)
        XCTAssertNil(old.filesFraction)
        let unknown = try JSONDecoder().decode(ProjectNavigation.self, from: Data(#"{"collapsedPane":"sideways"}"#.utf8))
        XCTAssertNil(unknown.collapsedPane, "an unknown value degrades to both showing")
    }

    func testFilesViewRoundTripsAndDefaultsToTree() throws {
        var nav = ProjectNavigation()
        nav.filesView = .changes
        XCTAssertEqual(try JSONDecoder().decode(ProjectNavigation.self, from: JSONEncoder().encode(nav)).filesView, .changes)
        XCTAssertEqual(try JSONDecoder().decode(ProjectNavigation.self, from: Data(#"{"showsFiles":true}"#.utf8)).filesView, .tree)
        XCTAssertEqual(try JSONDecoder().decode(ProjectNavigation.self, from: Data(#"{"filesView":"diff"}"#.utf8)).filesView, .tree)
    }

    // MARK: Scope membership

    private func agent(_ worktree: String?) -> TerminalSession {
        TerminalSession(
            projectID: UUID(),
            projectSocketPath: "/tmp/x.sock",
            initialCwd: worktree ?? "/repo",
            kind: .claude,
            worktreePath: worktree
        )
    }

    func testTheDBAgentLivesOnlyInTheLibrary() {
        let root = RootProject(cwd: "/repo")
        let worker = agent(nil)
        let db = TerminalSession(projectID: root.id, projectSocketPath: "/tmp/x.sock", initialCwd: "/repo", kind: .claude, agent: "orc-db")
        let shell = TerminalSession(projectID: root.id, projectSocketPath: "/tmp/x.sock", initialCwd: "/repo", agent: "orc-db")
        root.children = [worker, db, shell]
        XCTAssertTrue(db.isLibraryAgent)
        XCTAssertFalse(shell.isLibraryAgent, "only a Claude session is an agent")
        XCTAssertEqual(root.claudeAgents.map(\.id), [worker.id, db.id])
        XCTAssertEqual(root.workspaceAgents.map(\.id), [worker.id], "the workspace never lists the DB agent")
    }

    func testScopeOfASessionIsItsWorktreeOrMain() {
        let main = agent(nil)
        let wt = agent("/wt/nav")
        let sub = agent("/wt/nav/packages/api")
        let atRoot = agent("/repo")
        let keys = ["/wt/nav"]
        XCTAssertEqual(WorktreeScope.of(main, keys: keys, rootPath: "/repo"), .main)
        XCTAssertEqual(WorktreeScope.of(wt, keys: keys, rootPath: "/repo"), .worktree(path: "/wt/nav"))
        XCTAssertEqual(WorktreeScope.of(sub, keys: keys, rootPath: "/repo"), .worktree(path: "/wt/nav"),
                       "an agent in a worktree subfolder belongs to the worktree")
        XCTAssertEqual(WorktreeScope.of(atRoot, keys: keys + ["/repo"], rootPath: "/repo"), .main,
                       "a worktree path equal to the project root is the main checkout")
    }

    func testScopeIncludes() {
        let main = agent(nil)
        let wt = agent("/wt/nav")
        let keys = ["/wt/nav"]
        XCTAssertTrue(WorktreeScope.worktree(path: "/wt/nav").includes(wt, keys: keys, rootPath: "/repo"))
        XCTAssertTrue(WorktreeScope.main.includes(main, keys: keys, rootPath: "/repo"))
        XCTAssertFalse(WorktreeScope.main.includes(wt, keys: keys, rootPath: "/repo"))
        XCTAssertFalse(WorktreeScope.worktree(path: "/wt/nav").includes(main, keys: keys, rootPath: "/repo"))
    }

    func testSessionsInWorktreeAreTheOutermostOnes() {
        let root = RootProject(cwd: "/repo")
        let mainAgent = agent(nil)
        let wtChild = agent("/wt/nav")
        let wtGrandchild = agent("/wt/nav")
        let other = agent("/wt/hotfix")
        wtChild.children = [wtGrandchild]
        mainAgent.children = [wtChild]
        root.children = [mainAgent, other]

        let found = root.sessions(inWorktree: "/wt/nav/")
        XCTAssertEqual(found.map(\.id), [wtChild.id],
                       "the grandchild goes with its parent; main and other worktrees stay")
        XCTAssertEqual(root.sessions(inWorktree: "/wt/hotfix").map(\.id), [other.id])
        XCTAssertTrue(root.sessions(inWorktree: "/wt/gone").isEmpty)
    }

    func testVanishedWorktreesAreThoseWhoseDirectoryIsGone() {
        let root = RootProject(cwd: "/repo")
        root.children = [agent(nil), agent("/wt/nav"), agent("/wt/gone"), agent("/repo")]
        let vanished = root.vanishedWorktreePaths(exists: { $0 == "/wt/nav" })
        XCTAssertEqual(vanished, ["/wt/gone"],
                       "an existing worktree stays, and the main checkout is never vanished")
    }

    // MARK: git worktree list

    func testParsesLinkedWorktreesSkippingMainAndBare() {
        let porcelain = """
        worktree /repo
        HEAD 1111111111111111111111111111111111111111
        branch refs/heads/main

        worktree /repo-worktrees/navigation/
        HEAD 2222222222222222222222222222222222222222
        branch refs/heads/worktree/navigation

        worktree /repo-worktrees/detached
        HEAD 3333333333333333333333333333333333333333
        detached

        worktree /mirror.git
        bare

        """
        let linked = Worktrees.parseLinkedWorktrees(porcelain)
        XCTAssertEqual(linked, [
            LinkedWorktree(path: "/repo-worktrees/navigation", branch: "worktree/navigation"),
            LinkedWorktree(path: "/repo-worktrees/detached", branch: nil),
        ])
        XCTAssertEqual(linked.first?.name, "navigation")
    }

    func testParsesWithoutTrailingBlankLine() {
        let porcelain = "worktree /repo\nbranch refs/heads/main\n\nworktree /wt/a\nbranch refs/heads/a"
        XCTAssertEqual(Worktrees.parseLinkedWorktrees(porcelain), [LinkedWorktree(path: "/wt/a", branch: "a")])
    }
}
