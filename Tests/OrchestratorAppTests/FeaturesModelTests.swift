import OrchestratorProjectDocs
import XCTest
@testable import Orchestrator

/// The Features page's model over a docs folder on disk: the list and its filter, the tab on
/// show, a link to a thread, and the comment actions with a delivery that only records.
@MainActor
final class FeaturesModelTests: XCTestCase {
    private var root: URL!
    private var docs: URL!
    private var sent: [(session: UUID, text: String)] = []
    private var accepts = true
    private let project = UUID()
    private let agent = UUID()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("features-model-\(UUID().uuidString)", isDirectory: true)
        docs = root.appendingPathComponent("project-docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let catalog = FeatureCatalog(docs: docs)
        try catalog.create(feature: "alpha", title: "Alpha import", now: Self.day(1))
        try catalog.create(feature: "beta", title: "Beta export", now: Self.day(3))
        try catalog.create(feature: "gamma", title: "Gamma sync", now: Self.day(2))
        try edit("features/gamma/feature.md") { $0.replacingOccurrences(of: "**Status**: Discovery", with: "**Status**: Done, shipped") }
        XCTAssertTrue(try read("features/gamma/feature.md").contains("**Status**: Done, shipped"), "the template has a Status line to replace")
        try write("features/beta/resolved-issues.md", """
        # Resolved issues

        ## t1: The export times out
        **Task** T1 · **Status** Resolved

        **worker** (worker) · 2026-11-03 10:00
        Fixed.

        ## T2: Dates are off by one
        **Task** T2 · **Status** Open

        **supervisor** (supervisor) · 2026-11-03 11:00
        Looking at the time zone.
        """)
        try write("features/beta/tasks.md", """
        # Tasks

        | State | Task | Worker |
        |---|---|---|
        | Done | **T1** | a |
        | In progress | **T2** | b |
        | To do | **T3** | c |
        """)
        try write("features/beta/contract.md", "# Contract\n")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private static func day(_ day: Int) -> Date {
        var components = DateComponents()
        (components.year, components.month, components.day, components.hour) = (2026, 11, day, 9)
        return Calendar(identifier: .gregorian).date(from: components) ?? Date()
    }

    private func write(_ path: String, _ text: String) throws {
        let file = docs.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: docs.appendingPathComponent(path), encoding: .utf8)
    }

    private func edit(_ path: String, _ change: (String) -> String) throws {
        try write(path, change(try read(path)))
    }

    private func makeModel(_ given: ProjectDocsNavigation? = nil) -> FeaturesModel {
        let navigation = given ?? ProjectDocsNavigation()
        let owners = FeatureOwners(directory: root.appendingPathComponent("owners"))
        let delivery = CommentDelivery(owners: owners) { [weak self] _, session, text in
            guard let self, self.accepts else { return false }
            self.sent.append((session, text))
            return true
        }
        let agent = self.agent
        return FeaturesModel(projectID: project, docs: docs, navigation: navigation,
                             services: FeaturesServices(delivery: delivery, agentName: { $0 == agent ? "Docs agent" : nil }))
    }

    private func claim(_ feature: String) {
        FeatureOwners(directory: root.appendingPathComponent("owners")).set(feature: feature, session: agent, project: project)
    }

    // MARK: The list

    func testTheListIsNewestFirstAndFilters() async {
        let model = makeModel()
        XCTAssertNil(model.rows)
        XCTAssertNil(model.feature)
        await model.reload()
        XCTAssertEqual(model.rows?.map(\.id), ["beta", "gamma", "alpha"])
        XCTAssertEqual(model.feature?.id, "beta", "nothing picked shows the first")
        XCTAssertEqual(model.doneCount, 1)

        model.navigation.showsDoneFeatures = false
        XCTAssertEqual(model.visibleRows.map(\.id), ["beta", "alpha"])
        model.navigation.showsDoneFeatures = true
        model.navigation.featureQuery = "SYNC gam"
        XCTAssertEqual(model.visibleRows.map(\.id), ["gamma"])
        XCTAssertEqual(model.feature?.id, "gamma", "nothing picked follows the filter")

        model.pick(feature: "alpha")
        XCTAssertEqual(model.feature?.id, "alpha", "a picked feature stays on show when the filter hides it")
        XCTAssertEqual(model.visibleRows.map(\.id), ["gamma"])
        model.navigation.featureQuery = "nothing-matches"
        XCTAssertTrue(model.visibleRows.isEmpty)
        XCTAssertEqual(model.feature?.id, "alpha")
    }

    func testTheListShowsTheOwnerAndTheCommentsWaiting() async throws {
        claim("beta")
        let store = CommentStore(docs: docs)
        try store.add(feature: "beta", body: "First")
        let answered = try store.add(feature: "beta", body: "Second")
        try store.reply(feature: "beta", id: answered.id, text: "Done.")
        let model = makeModel()
        await model.reload()
        let row = try XCTUnwrap(model.rows?.first { $0.id == "beta" })
        XCTAssertEqual(row.owner, agent)
        XCTAssertEqual(model.agentName(row.owner), "Docs agent")
        XCTAssertEqual(row.open, 2)
        XCTAssertEqual(row.waiting, 1, "an answered comment is not waiting")
        XCTAssertNil(model.rows?.first { $0.id == "alpha" }?.owner)
    }

    func testANewFeatureIsCreatedFromItsNameAndPicked() async {
        let model = makeModel()
        await model.reload()
        model.isCreating = true
        let made = await model.createFeature(name: "  Private mode (v2) ")
        XCTAssertTrue(made)
        XCTAssertFalse(model.isCreating)
        XCTAssertEqual(model.feature?.id, "private-mode-v2")
        XCTAssertEqual(model.feature?.title, "Private mode (v2)")
        XCTAssertEqual(model.rows?.first?.id, "private-mode-v2", "started now: newest")

        let again = await model.createFeature(name: "private mode v2")
        XCTAssertFalse(again)
        let empty = await model.createFeature(name: " ?! ")
        XCTAssertFalse(empty)
        XCTAssertEqual(FeaturesLoader.featureID(fromName: "Émile's CSV—export"), "mile-s-csv-export")
    }

    // MARK: Tabs

    func testTabSelection() async throws {
        let model = makeModel()
        await model.reload()
        XCTAssertEqual(model.tabs.map(\.id), ["info", "design", "how", "decisions", "security", "tasks", "issues", "contract"])
        XCTAssertEqual(model.tab?.id, "info", "nothing picked shows the first tab that has its file")
        model.pick(tab: "tasks")
        XCTAssertEqual(model.tab?.id, "tasks")
        XCTAssertEqual(model.taskSummary, TaskSummary(done: 1, total: 3))

        model.pick(feature: "alpha")
        XCTAssertTrue(model.tabs.isEmpty, "another feature's tabs are never shown")
        await model.loadDetail()
        XCTAssertEqual(model.tab?.id, "info", "each feature keeps its own tab")
        model.pick(feature: "beta")
        await model.loadDetail()
        XCTAssertEqual(model.tab?.id, "tasks")

        let design = try XCTUnwrap(model.tabs.first { $0.kind == .design })
        XCTAssertEqual(model.screen(of: design)?.file, "design/01-screen.html")

        try FileManager.default.removeItem(at: docs.appendingPathComponent("features/alpha/feature.md"))
        model.pick(feature: "alpha")
        await model.reload()
        XCTAssertEqual(model.tab?.id, "design", "a missing file is not the default tab")
    }

    func testTheTaskSummaryCountsRowsWithAStateColumn() {
        XCTAssertNil(TaskSummary.parse("# Tasks\n\n| Task | Owner |\n|---|---|\n| a | b |\n"))
        XCTAssertNil(TaskSummary.parse("No table."))
        let two = """
        | Status | Task |
        |:--|--:|
        | **Done** | a \\| b |
        | done 2026-11-01 | c |

        ```
        | State | x |
        |---|---|
        | Done | y |
        ```

        | Task | State |
        |---|---|
        | d | Blocked |
        """
        XCTAssertEqual(TaskSummary.parse(two), TaskSummary(done: 2, total: 3))
    }

    // MARK: Resolved issues

    func testThreadsListOpenFirstAndALinkLandsOnItsThread() async throws {
        let navigation = ProjectDocsNavigation()
        let model = makeModel(navigation)
        await model.reload()
        XCTAssertEqual(model.threads.map(\.id), ["t2", "t1"], "open first")
        XCTAssertEqual(model.thread?.id, "t2")

        let url = try XCTUnwrap(DocsPageURL.url(projectID: project, path: "project-docs/features/beta/resolved-issues.md", anchor: "T1"))
        let link = try XCTUnwrap(DocsPageURL.parse(url))
        XCTAssertEqual(navigation.open(link, folder: "project-docs"), .features)
        XCTAssertEqual(model.feature?.id, "beta")
        XCTAssertEqual(model.tab?.id, "issues")
        XCTAssertEqual(model.thread?.id, "t1")
        XCTAssertEqual(navigation.pendingAnchor, "T1")

        model.pick(thread: "t2")
        XCTAssertEqual(model.thread?.id, "t2")
        XCTAssertEqual(FeaturesModel.thread(for: CommentAnchor(tab: "issues", heading: "t1"), in: model.threads)?.id, "t1")
        XCTAssertEqual(FeaturesModel.thread(for: CommentAnchor(tab: "issues", heading: "", text: "Looking at the time zone."), in: model.threads)?.id, "t2")
    }

    // MARK: Comments

    func testACommentIsSavedAndDeliveredToTheOwner() async throws {
        claim("beta")
        let model = makeModel()
        await model.reload()
        let anchor = CommentAnchor(tab: "decisions", label: "Decisions › D1 › \"Choice\"", heading: "d1", text: "Choice: one.")
        let saved = await model.addComment(anchor: anchor, body: "  Why this choice?  ")
        XCTAssertTrue(saved)
        XCTAssertEqual(model.comments.map(\.id), ["c1"])
        XCTAssertEqual(model.comments.first?.anchor, anchor)
        XCTAssertEqual(model.comments.first?.body, "Why this choice?")
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.session, agent)
        XCTAssertTrue(sent.first?.text.contains("Why this choice?") ?? false)
        XCTAssertTrue(sent.first?.text.contains("Comment id: c1") ?? false)
        XCTAssertEqual(model.notice, FeaturesModel.Notice(text: "Sent to Docs agent"))
        XCTAssertTrue(model.navigation.showsComments, "saving opens the panel")
        XCTAssertEqual(model.rows?.first { $0.id == "beta" }?.waiting, 1)
        XCTAssertTrue(try read("features/beta/comments.json").contains("\"heading\": \"d1\""))

        let refused = await model.addComment(anchor: anchor, body: "   ")
        XCTAssertFalse(refused)
        XCTAssertEqual(model.notice?.isError, true)
        XCTAssertEqual(sent.count, 1)
    }

    func testACommentWaitsWhenNobodyClaimedTheFeatureOrTheOwnerIsGone() async {
        let model = makeModel()
        await model.reload()
        await model.addComment(anchor: CommentAnchor(tab: "info"), body: "Anyone?")
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(model.notice?.text, "Waiting: no agent has claimed this feature")
        XCTAssertEqual(model.comments.count, 1, "the comment is saved all the same")

        claim("beta")
        accepts = false
        await model.addComment(anchor: CommentAnchor(tab: "info"), body: "Still there?")
        XCTAssertEqual(model.notice?.text, "Waiting: the agent that claimed this feature is closed")
        XCTAssertNil(model.rows?.first { $0.id == "beta" }?.owner, "a gone owner is cleared")
    }

    func testReplyResolveReopenDelete() async throws {
        claim("beta")
        let model = makeModel()
        await model.reload()
        await model.addComment(anchor: CommentAnchor(tab: "info"), body: "One")
        try CommentStore(docs: docs).reply(feature: "beta", id: "c1", text: "Changed it.")
        await model.reload()
        XCTAssertEqual(model.comments.first?.isWaitingForAgent, false)

        model.replyingTo = "c1"
        model.replyText = "Not quite."
        let replied = await model.reply(to: "c1", text: model.replyText)
        XCTAssertTrue(replied)
        XCTAssertNil(model.replyingTo)
        XCTAssertEqual(model.replyText, "")
        XCTAssertEqual(model.comments.first?.replies.map(\.author), ["Claude", "you"])
        XCTAssertEqual(sent.count, 2, "an operator reply is delivered too")
        XCTAssertTrue(sent.last?.text.contains("replied under comment c1") ?? false)
        XCTAssertTrue(sent.last?.text.contains("Not quite.") ?? false)
        XCTAssertEqual(model.comments.first?.isWaitingForAgent, true)

        await model.resolve("c1")
        XCTAssertEqual(model.openComments.count, 0)
        XCTAssertEqual(model.resolvedComments.map(\.id), ["c1"])
        XCTAssertEqual(sent.count, 2, "resolving sends nothing")
        await model.reopen("c1")
        XCTAssertEqual(model.openComments.map(\.id), ["c1"])

        model.pendingDelete = model.comments.first
        await model.delete("c1")
        XCTAssertTrue(model.comments.isEmpty)
        XCTAssertNil(model.pendingDelete)
        await model.resolve("c9")
        XCTAssertEqual(model.notice?.isError, true)
    }

    func testShowingACommentGoesToItsTabScreenAndThread() async throws {
        let model = makeModel()
        await model.reload()
        let store = CommentStore(docs: docs)
        let onScreen = try store.add(feature: "beta", anchor: CommentAnchor(tab: "design", text: "T", screen: "design/01-screen.html", selector: "h1"), body: "a")
        let onThread = try store.add(feature: "beta", anchor: CommentAnchor(tab: "issues", heading: "t1", text: "Fixed."), body: "b")
        let gone = try store.add(feature: "beta", anchor: CommentAnchor(tab: "spike"), body: "c")
        await model.reload()

        model.show(onScreen)
        XCTAssertEqual(model.tab?.id, "design")
        XCTAssertEqual(model.navigation.designScreens["beta"], "design/01-screen.html")
        let first = try XCTUnwrap(model.focus)
        XCTAssertEqual(first.comment.id, onScreen.id)

        model.show(onThread)
        XCTAssertEqual(model.tab?.id, "issues")
        XCTAssertEqual(model.thread?.id, "t1")
        let second = try XCTUnwrap(model.focus)
        XCTAssertNotEqual(second.token, first.token)
        model.settleFocus(token: first.token, found: true)
        XCTAssertNotNil(model.focus, "an older page's answer doesn't settle a newer focus")
        model.settleFocus(token: second.token, found: false)
        XCTAssertNil(model.focus)
        XCTAssertEqual(model.notice?.isError, true)

        model.show(gone)
        XCTAssertEqual(model.tab?.id, "issues", "a comment on a tab that is gone moves nothing")
        XCTAssertNil(model.focus)

        model.navigation.pick(tab: "info", of: "beta")
        model.navigation.showsComments = false
        model.navigation.commentToShow = onThread.id
        model.showRequestedComment()
        XCTAssertNil(model.navigation.commentToShow, "taken once")
        XCTAssertEqual(model.tab?.id, "issues")
        XCTAssertEqual(model.focus?.comment.id, onThread.id)
        XCTAssertTrue(model.navigation.showsComments)

        model.open(comment: onThread.id)
        XCTAssertEqual(model.panelFocus, onThread.id)
        model.composing(true, revision: 4)
        model.composing(true, revision: 9)
        XCTAssertEqual(model.heldRevision, 4, "pages stay on the revision the composer opened on")
        model.composing(false, revision: 9)
        XCTAssertNil(model.heldRevision)
    }

    func testTheLayoutGivesWayInANarrowPane() {
        let wide = FeaturesLayout(width: 1500)
        XCTAssertTrue(wide.listBeside && wide.panelBeside && wide.threadsBeside(panelShown: true))
        let window900 = FeaturesLayout(width: 900)
        XCTAssertTrue(window900.listBeside && window900.panelBeside)
        XCTAssertFalse(window900.threadsBeside(panelShown: true), "beside the panel the threads become a menu")
        XCTAssertTrue(window900.threadsBeside(panelShown: false))
        let pane = FeaturesLayout(width: 640)
        XCTAssertTrue(pane.listBeside)
        XCTAssertFalse(pane.panelBeside, "the panel takes the page's place")
        XCTAssertEqual(pane.panelWidth, pane.contentWidth)
        XCTAssertFalse(pane.threadsBeside(panelShown: false))
        XCTAssertFalse(pane.showsStatus)
        let narrow = FeaturesLayout(width: 480)
        XCTAssertFalse(narrow.listBeside)
        XCTAssertEqual(narrow.contentWidth, 480)
    }
}
