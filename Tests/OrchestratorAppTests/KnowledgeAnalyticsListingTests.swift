import OrchestratorProjectDocs
import XCTest
@testable import Orchestrator

/// The Analytics page's logic: what the cards count, the tables' filter, sort and "show more",
/// the navigation it keeps, and the model's load.
final class KnowledgeAnalyticsListingTests: XCTestCase {
    private let project = UUID()
    private let now = Date(timeIntervalSince1970: 1_794_500_000)

    private func report(_ period: KnowledgeUsageReport.Period = .days(30)) -> KnowledgeUsageReport {
        let fixture = KnowledgeAnalyticsFixture(project: project, now: now)
        return KnowledgeUsageReport.make(events: fixture.events, agents: fixture.agents, documents: KnowledgeAnalyticsFixture.documents,
                                         period: period, now: now)
    }

    private func listing(_ table: KnowledgeAnalyticsTable, problemsOnly: Bool = false, sort: KnowledgeAnalyticsSort? = nil,
                         extraRows: Int = 0) -> KnowledgeAnalyticsListing {
        KnowledgeAnalyticsListing.make(report: report(), table: table, problemsOnly: problemsOnly, sort: sort, extraRows: extraRows, now: now)
    }

    private func title(_ row: KnowledgeAnalyticsRow, _ column: KnowledgeAnalyticsColumn) -> String {
        if case .title(let text, _, _)? = row.cells[column] { return text }
        return ""
    }

    // MARK: The cards

    func testTheCardsAndTheTablesCountTheSameThings() {
        let report = report()
        let summary = KnowledgeAnalyticsSummary.make(report)
        XCTAssertFalse(summary.isEmpty)
        XCTAssertEqual(summary.documents, 15)
        XCTAssertEqual(summary.neverOpened, 5)
        XCTAssertEqual(summary.editors, 11)
        XCTAssertEqual(summary.didNotRead, 3)
        XCTAssertEqual(summary.readFirst + summary.didNotRead, summary.editors)
        XCTAssertEqual(summary.problems[.agents], summary.didNotRead, "the Read before editing card and the toggle")
        XCTAssertGreaterThan(summary.emptySearches, 0)
        XCTAssertEqual(summary.problems[.searches], listing(.searches, problemsOnly: true).total)
        XCTAssertGreaterThan(summary.emptySearches, summary.problems[.searches] ?? 0,
                             "the card counts searches, the toggle counts queries: fewer, and under other words")
        XCTAssertEqual(summary.days.count, 30)
        XCTAssertEqual(summary.dayPeak, summary.days.map { $0.opens + $0.searches }.max())
        XCTAssertEqual(summary.days.reduce(0) { $0 + $1.opens }, summary.opens, "the chart adds up to the Opens card")
        XCTAssertEqual(summary.days.reduce(0) { $0 + $1.searches }, summary.searches)
    }

    func testAnEmptyReportIsEmpty() {
        let empty = KnowledgeUsageReport.make(events: [], agents: [], documents: KnowledgeAnalyticsFixture.documents, period: .days(30), now: now)
        let summary = KnowledgeAnalyticsSummary.make(empty)
        XCTAssertTrue(summary.isEmpty)
        XCTAssertEqual(summary.dayPeak, 1, "never a division by zero")
        XCTAssertEqual(summary.neverOpened, 15)
    }

    /// A document used in the period and deleted since keeps its row, and is in no "of N documents".
    func testADeletedDocumentIsListedAndNeverCounted() {
        let fixture = KnowledgeAnalyticsFixture(project: project, now: now)
        let session = UUID()
        func event(_ kind: KnowledgeUsageEvent.Kind, _ slug: String, _ ago: TimeInterval) -> KnowledgeUsageEvent {
            KnowledgeUsageEvent(at: now.addingTimeInterval(-ago), project: project, session: session, agent: "cleaner", kind: kind, source: .file,
                                slug: slug, query: nil, hits: [], hitCount: nil)
        }
        // "retired-notes" was opened twice, "scratch-notes" only written; neither file exists any more.
        let extra = [event(.open, "retired-notes", 7200), event(.open, "retired-notes", 3 * 3600), event(.write, "scratch-notes", 3600)]
        let before = KnowledgeAnalyticsSummary.make(report())
        let report = KnowledgeUsageReport.make(events: fixture.events + extra, agents: fixture.agents,
                                               documents: KnowledgeAnalyticsFixture.documents, period: .days(30), now: now)
        XCTAssertEqual(report.documents.count, 17, "both keep a row")
        XCTAssertEqual(Set(report.documents.filter { !$0.exists }.map(\.slug)), ["retired-notes", "scratch-notes"])

        let summary = KnowledgeAnalyticsSummary.make(report)
        XCTAssertEqual(summary.documents, 15, "of N documents: those that exist now")
        XCTAssertEqual(summary.openedDocuments, before.openedDocuments, "the opened deleted one is not among the N opened")
        XCTAssertEqual(summary.neverOpened, 5, "the unopened deleted one is not never opened")
        XCTAssertEqual(summary.problems[.documents], 5)
        XCTAssertEqual(summary.opens, before.opens + 2, "its opens still happened")

        let all = KnowledgeAnalyticsListing.make(report: report, table: .documents, problemsOnly: false, sort: nil, extraRows: 100, now: now)
        XCTAssertEqual(all.total, 17)
        let opened = all.rows.first { $0.id == "document:retired-notes" }
        XCTAssertEqual(opened?.cells[.document], .title("retired-notes", sub: "deleted", mono: false))
        XCTAssertNil(opened?.slug, "there is no document to open")
        XCTAssertEqual(opened?.compactSub, "deleted · opened 2 h ago")
        if case .bar("2", _)? = opened?.cells[.documentOpens] {} else { XCTFail("its opens show: \(String(describing: opened?.cells[.documentOpens]))") }
        let written = all.rows.first { $0.id == "document:scratch-notes" }
        XCTAssertEqual(written?.cells[.document], .title("scratch-notes", sub: "deleted", mono: false))
        XCTAssertEqual(written?.cells[.documentOpens], .dash(help: "Deleted since. No agent opened it in this period"), "never the \"never\" flag")
        XCTAssertEqual(written?.compactSub, "deleted")

        let never = KnowledgeAnalyticsListing.make(report: report, table: .documents, problemsOnly: true, sort: nil, extraRows: 100, now: now)
        XCTAssertEqual(never.total, 5)
        XCTAssertEqual(Set(never.rows.compactMap(\.slug)), KnowledgeAnalyticsFixture.neverOpened)
        XCTAssertFalse(never.rows.contains { $0.id == "document:scratch-notes" })
    }

    /// The Searches card says "N found nothing" (searches). The toggle counts the queries whose
    /// latest tool search found nothing, so it must not say "found nothing" too.
    func testTheSearchesToggleKeepsOnlyUnansweredQueries() {
        // Every row the toggle keeps did find nothing the last time it was asked through the tool.
        let kept = listing(.searches, problemsOnly: true, extraRows: 100)
        let unanswered = report().searches.filter { $0.lastHitCount == 0 }
        XCTAssertFalse(unanswered.isEmpty)
        XCTAssertEqual(kept.total, unanswered.count)
        XCTAssertEqual(kept.rows.count, unanswered.count)
    }

    // MARK: Filter, sort, show more

    func testShowMoreAddsTenRows() {
        let first = listing(.documents)
        XCTAssertEqual(first.rows.count, 10)
        XCTAssertEqual(first.total, 15)
        XCTAssertEqual(first.more, 5, "Show 5 more of 15")
        let all = listing(.documents, extraRows: 10)
        XCTAssertEqual(all.rows.count, 15)
        XCTAssertEqual(all.more, 0)
        XCTAssertEqual(Array(all.rows.prefix(10)), first.rows, "the rows already shown stay where they are")
    }

    func testOnlyProblemsKeepsTheProblems() {
        let never = listing(.documents, problemsOnly: true)
        XCTAssertEqual(Set(never.rows.compactMap(\.slug)), KnowledgeAnalyticsFixture.neverOpened)
        XCTAssertTrue(never.rows.allSatisfy { $0.isDim && $0.cells[.documentOpens] == .flag("never", help: "No agent opened it in this period", note: nil) })
        XCTAssertEqual(never.rows.first?.cells[.documentLast], .dash(help: nil))

        let nothing = listing(.searches, problemsOnly: true)
        XCTAssertFalse(nothing.rows.isEmpty)
        XCTAssertTrue(nothing.rows.allSatisfy { if case .flag("none", _, nil)? = $0.cells[.results] { return true } else { return false } })

        let skipped = listing(.agents, problemsOnly: true)
        XCTAssertEqual(skipped.total, 3)
        let notes = skipped.rows.map { row -> String? in
            if case .flag("no", _, let note)? = row.cells[.readFirst] { return note }
            return "not a flag"
        }
        XCTAssertEqual(notes.filter { $0 == "had index" }.count, 1, "one of them was launched with the index")
        XCTAssertEqual(notes.filter { $0 == nil }.count, 2)
    }

    func testSortingByAColumnAndBack() {
        let unsorted = listing(.documents, extraRows: 10)
        let byTitle = listing(.documents, sort: .init(column: KnowledgeAnalyticsColumn.document.rawValue, ascending: true), extraRows: 10)
        let titles = byTitle.rows.map { title($0, .document) }
        XCTAssertEqual(titles, titles.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
        XCTAssertEqual(Set(byTitle.rows.map(\.id)), Set(unsorted.rows.map(\.id)))

        // Never opened documents have no date: last in both directions.
        for ascending in [true, false] {
            let byLast = listing(.documents, sort: .init(column: KnowledgeAnalyticsColumn.documentLast.rawValue, ascending: ascending), extraRows: 10)
            XCTAssertEqual(Set(byLast.rows.suffix(5).compactMap(\.slug)), KnowledgeAnalyticsFixture.neverOpened, "ascending: \(ascending)")
        }

        let report = report()
        let byEdits = listing(.agents, sort: .init(column: KnowledgeAnalyticsColumn.codeEdits.rawValue, ascending: false), extraRows: 10)
        XCTAssertEqual(byEdits.rows.map(\.id), report.agents.enumerated().sorted {
            $0.element.codeEdits != $1.element.codeEdits ? $0.element.codeEdits > $1.element.codeEdits : $0.offset < $1.offset
        }.map { "agent:" + $0.element.session.uuidString }, "equal rows keep the report's order")

        let unknown = listing(.agents, sort: .init(column: "no such column", ascending: true), extraRows: 10)
        XCTAssertEqual(unknown.rows.map(\.id), report.agents.map { "agent:" + $0.session.uuidString })
        XCTAssertNil(unknown.sort)
    }

    func testCellsSayNothingWithADash() {
        let agents = listing(.agents, extraRows: 10)
        let idle = agents.rows.filter { $0.cells[.readFirst] == .dash(help: "It never edited code") }
        XCTAssertEqual(idle.count, 2, "two agents never edited code")
        XCTAssertTrue(idle.allSatisfy { $0.cells[.codeEdits] == .dash(help: nil) && $0.compactSub == "no code edits" })
        XCTAssertEqual(KnowledgeAnalyticsColumn.columns(of: .agents, fit: .compact), [.agent, .readFirst, .agentNudges], "the narrowest pane says the code edits under the name")
        XCTAssertEqual(KnowledgeAnalyticsColumn.columns(of: .documents, fit: .compact), [.document, .documentOpens], "and when a document was last opened")
        let documents = listing(.documents, extraRows: 100).rows
        XCTAssertTrue(documents.contains { $0.compactSub?.hasPrefix("opened ") == true })
        XCTAssertTrue(documents.filter(\.isDim).allSatisfy { $0.compactSub == nil }, "a document never opened keeps its area and slug")
        XCTAssertTrue(documents.allSatisfy { $0.slug != nil }, "every document that exists opens")
        XCTAssertTrue(agents.rows.contains { $0.cells[.readFirst] == .text("yes") })
        let searches = listing(.searches, extraRows: 10)
        let grep = searches.rows.first { title($0, .search) == "MinimumSizeBoundary" }
        XCTAssertEqual(grep?.cells[.search], .title("MinimumSizeBoundary", sub: "file search", mono: true))
        XCTAssertNil(grep?.slug, "only a document row opens something")
    }

    func testAgo() {
        XCTAssertNil(KnowledgeAnalyticsListing.ago(nil, now: now))
        XCTAssertEqual(KnowledgeAnalyticsListing.ago(now.addingTimeInterval(-59 * 60), now: now), "just now")
        XCTAssertEqual(KnowledgeAnalyticsListing.ago(now.addingTimeInterval(-5 * 3600 - 10), now: now), "5 h ago")
        XCTAssertEqual(KnowledgeAnalyticsListing.ago(now.addingTimeInterval(-3 * 86400 - 10), now: now), "3 d ago")
    }

    func testANarrowPaneDropsTheSecondaryColumns() {
        XCTAssertEqual(KnowledgeAnalyticsFit(width: 1400), .wide)
        XCTAssertEqual(KnowledgeAnalyticsFit(width: 627), .narrow, "the pane of a 900pt window")
        XCTAssertEqual(KnowledgeAnalyticsFit(width: 367), .compact)
        XCTAssertEqual(KnowledgeAnalyticsFit(width: 627, scale: 1.4), .compact, "Bigger Text: the columns are wider, so the same pane holds fewer")
        XCTAssertEqual(KnowledgeAnalyticsFit(width: 1400, scale: 1.4), .wide)
        XCTAssertEqual(KnowledgeAnalyticsColumn.columns(of: .documents, fit: .narrow), [.document, .documentOpens, .documentLast])
        XCTAssertEqual(KnowledgeAnalyticsColumn.columns(of: .searches, fit: .narrow), [.search, .asked, .results, .searchLast])
        XCTAssertEqual(KnowledgeAnalyticsColumn.columns(of: .agents, fit: .narrow), [.agent, .codeEdits, .readFirst, .agentNudges, .lastActive])
        for table in KnowledgeAnalyticsTable.allCases {
            let wide = KnowledgeAnalyticsColumn.columns(of: table, fit: .wide)
            XCTAssertEqual(wide.filter { $0.width(.wide) == nil }.count, table == .nudges ? 2 : 1,
                           "one column takes the rest (Nudges: the agent and what it asked to read share it)")
            XCTAssertTrue(Set(KnowledgeAnalyticsColumn.columns(of: table, fit: .compact)).isSubset(of: Set(wide)))
        }
    }

    // MARK: Navigation

    @MainActor
    func testNavigationKeepsWhatWasPickedPerTable() {
        let navigation = ProjectDocsNavigation()
        XCTAssertEqual(navigation.analyticsPeriod, .month)
        XCTAssertEqual(navigation.analyticsPeriod.report, .days(30))
        XCTAssertEqual(KnowledgeAnalyticsPeriod.all.report, .all)

        navigation.toggleKnowledgeProblems()
        navigation.toggleKnowledgeAnalytics()
        XCTAssertTrue(navigation.showsKnowledgeAnalytics)
        XCTAssertFalse(navigation.showsKnowledgeProblems, "one of the two shows")
        navigation.toggleKnowledgeProblems()
        XCTAssertFalse(navigation.showsKnowledgeAnalytics)
        navigation.toggleKnowledgeAnalytics()

        // Name columns sort A to Z first, numbers largest first; a third click is the report's order.
        navigation.cycleAnalyticsSort(of: .agents, column: "codeEdits", ascendingFirst: false)
        XCTAssertEqual(navigation.analyticsSorts[.agents], .init(column: "codeEdits", ascending: false))
        navigation.cycleAnalyticsSort(of: .agents, column: "codeEdits", ascendingFirst: false)
        XCTAssertEqual(navigation.analyticsSorts[.agents], .init(column: "codeEdits", ascending: true))
        navigation.cycleAnalyticsSort(of: .agents, column: "codeEdits", ascendingFirst: false)
        XCTAssertNil(navigation.analyticsSorts[.agents])
        navigation.cycleAnalyticsSort(of: .agents, column: "agent", ascendingFirst: true)
        navigation.cycleAnalyticsSort(of: .documents, column: "documentOpens", ascendingFirst: false)
        XCTAssertEqual(navigation.analyticsSorts[.agents], .init(column: "agent", ascending: true), "each table keeps its own sort")

        // A card's flag: that table, only its problems, in the report's order, from the top.
        navigation.analyticsExtraRows[.agents] = 20
        navigation.showAnalyticsProblems(of: .agents)
        XCTAssertEqual(navigation.analyticsTable, .agents)
        XCTAssertEqual(navigation.analyticsProblemsOnly, [.agents])
        XCTAssertNil(navigation.analyticsSorts[.agents])
        XCTAssertNil(navigation.analyticsExtraRows[.agents])
        XCTAssertNotNil(navigation.analyticsSorts[.documents])

        // A document row opens the document; coming back to Analytics lands where it was.
        let link = DocsLink(projectID: project, path: "project-docs/knowledge/play-ledger.md")
        XCTAssertEqual(navigation.open(link, folder: "project-docs"), .knowledge)
        XCTAssertEqual(navigation.knowledgeSlug, "play-ledger")
        XCTAssertFalse(navigation.showsKnowledgeAnalytics)
        navigation.toggleKnowledgeAnalytics()
        XCTAssertEqual(navigation.analyticsTable, .agents)
        XCTAssertEqual(navigation.analyticsProblemsOnly, [.agents])
    }

    // MARK: The model

    @MainActor
    func testTheModelReadsTheRecorderAndListsTheTable() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orc-kb-analytics-\(UUID().uuidString.prefix(8))")
        let knowledge = folder.appendingPathComponent("project-docs/knowledge")
        try FileManager.default.createDirectory(at: knowledge, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        for document in KnowledgeAnalyticsFixture.documents {
            try "---\nsummary: About it.\narea: \(document.area)\n---\n# \(document.title)\n".write(
                to: knowledge.appendingPathComponent(document.slug + ".md"), atomically: true, encoding: .utf8)
        }
        let database = try KnowledgeUsageDatabase(url: folder.appendingPathComponent("kb-analytics.sqlite"))
        let fixture = KnowledgeAnalyticsFixture(project: project, now: Date())
        for event in fixture.events { try database.record(event) }
        for call in fixture.calls { try database.noteToolCall(project: project, session: call.session, agent: call.agent, at: call.at, isCodeEdit: call.isCodeEdit) }
        let recorder = KnowledgeUsageRecorder(database: database)
        let docs = folder.appendingPathComponent("project-docs")

        let model = KnowledgeAnalyticsModel()
        XCTAssertEqual(model.content, .loading)
        await model.relist(.init(table: .documents, problemsOnly: false, sort: nil, extraRows: 0))
        XCTAssertNil(model.listing, "nothing to list before a report")

        await model.load(recorder: recorder, project: project, docs: docs, period: .days(30))
        guard case .ready(let summary) = model.content else { return XCTFail("\(model.content)") }
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.generation, 1)
        XCTAssertEqual(summary.documents, 15)
        XCTAssertEqual(summary.neverOpened, 5)
        XCTAssertEqual(summary.didNotRead, 3)
        await model.relist(.init(table: .agents, problemsOnly: true, sort: nil, extraRows: 0))
        XCTAssertEqual(model.listing?.table, .agents)
        XCTAssertEqual(model.listing?.total, 3)

        // Another project has nothing; no recorder is its own state.
        await model.load(recorder: recorder, project: UUID(), docs: docs, period: .all)
        guard case .ready(let other) = model.content else { return XCTFail("\(model.content)") }
        XCTAssertTrue(other.isEmpty)
        await model.load(recorder: nil, project: project, docs: docs, period: .days(7))
        XCTAssertEqual(model.content, .unavailable)
        await model.relist(.init(table: .agents, problemsOnly: true, sort: nil, extraRows: 0))
        XCTAssertNil(model.listing)
    }
}
