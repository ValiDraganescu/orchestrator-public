import AppKit
import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI
import XCTest
@testable import Orchestrator

/// A headless look at Library ▸ Knowledge ▸ Analytics: the real page in a window that is never
/// on screen, over a real analytics database filled with a month of made-up use
/// (`KnowledgeAnalyticsFixture`), in a throwaway repository. Nothing of the user's is read.
///
/// Opt-in. It writes `analytics-<width>-<theme>[-<what>].png` for 1760, 900 and 640pt, light and dark:
///
///     ORC_KB_ANALYTICS_SHOTS_OUT=<folder for the PNGs> ORCHESTRATOR_APP_SUPPORT_NAMESPACE=OrchestratorTest \
///     swift test --filter KnowledgeAnalyticsRenderCheck
@MainActor
final class KnowledgeAnalyticsRenderCheck: XCTestCase {
    private static let looks: [(suffix: String, appearance: NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]
    private static let widths: [CGFloat] = [1760, 900, 640]
    private static let deletedSlug = "old-release-checklist"

    func testRendersTheAnalyticsPage() async throws {
        guard let out = ProcessInfo.processInfo.environment["ORC_KB_ANALYTICS_SHOTS_OUT"] else {
            throw XCTSkip("set ORC_KB_ANALYTICS_SHOTS_OUT")
        }
        let files = FileManager.default
        let stage = try Stage(output: URL(fileURLWithPath: out, isDirectory: true))
        defer { stage.finish() }
        let scratch = files.temporaryDirectory.appendingPathComponent("orc-kb-analytics-render-\(UUID().uuidString.prefix(8))")
        defer { try? files.removeItem(at: scratch) }
        let repo = scratch.appendingPathComponent("project")
        try files.createDirectory(at: repo, withIntermediateDirectories: true)
        for arguments in [["init", "-q", "-b", "main"], ["-c", "user.name=check", "-c", "user.email=check@example.invalid", "commit", "-q", "--allow-empty", "-m", "start"]] {
            try Self.git(arguments, in: repo.path)
        }
        let store = ProjectDocsStore(checkout: DocsCheckout(git: DocsGit(logDirectory: scratch.appendingPathComponent("logs").path)),
                                     settingsDirectory: scratch.appendingPathComponent("settings"), commitsAutomatically: false,
                                     refreshesOnActivate: false)
        let project = RootProject(cwd: repo.path, customTitle: "analytics", defaultBranch: "main")
        project.refreshIsGitRepo()
        await store.setUp(DocsProject(project))
        XCTAssertNil(store.errors[project.id], store.errors[project.id] ?? "")
        let docs = try XCTUnwrap(store.docs(of: project.id), "set up leaves the docs ready")

        // The knowledge base and a month of its use.
        let base = KnowledgeBase(docs: docs)
        try files.createDirectory(at: base.folder, withIntermediateDirectories: true)
        for document in KnowledgeAnalyticsFixture.documents {
            try "---\nsummary: What the next agent needs to know about it.\narea: \(document.area)\n---\n# \(document.title)\n\nSee [the index](INDEX.md).\n"
                .write(to: base.folder.appendingPathComponent(document.slug + ".md"), atomically: true, encoding: .utf8)
        }
        try base.writeIndex()
        let database = try KnowledgeUsageDatabase(url: scratch.appendingPathComponent("kb-analytics.sqlite"))
        let fixture = KnowledgeAnalyticsFixture(project: project.id, now: Date())
        for event in fixture.events { try database.record(event) }
        for call in fixture.calls {
            try database.noteToolCall(project: project.id, session: call.session, agent: call.agent, at: call.at, isCodeEdit: call.isCodeEdit)
        }
        // A document agents opened and wrote in the month, deleted since: no file, only events.
        if let session = fixture.calls.first {
            let hoursAgo: [TimeInterval] = [5, 26, 49]
            for ago in hoursAgo.map({ $0 * 3600 }) {
                try database.record(KnowledgeUsageEvent(at: Date().addingTimeInterval(-ago), project: project.id, session: session.session,
                                                        agent: session.agent, kind: .open, source: .file, slug: Self.deletedSlug,
                                                        query: nil, hits: [], hitCount: nil))
            }
        }
        let recorder = KnowledgeUsageRecorder(database: database)
        let report = await recorder.report(project: project.id, docs: docs, period: .days(30), now: Date())
        stage.note("fixture: \(report.documents.count) documents, \(report.searches.count) queries, \(report.agents.count) agents, \(report.days.count) days; "
            + "totals \(report.totals)")
        XCTAssertGreaterThanOrEqual(report.documents.count, 14)
        XCTAssertEqual(report.documents.filter { !$0.exists }.map(\.slug), [Self.deletedSlug])
        XCTAssertEqual(KnowledgeAnalyticsSummary.make(report).documents, KnowledgeAnalyticsFixture.documents.count, "the cards count the documents that exist")
        XCTAssertGreaterThanOrEqual(report.searches.count, 14)
        XCTAssertGreaterThanOrEqual(report.agents.count, 12)
        XCTAssertTrue(report.agents.contains { $0.readBeforeFirstEdit == false && $0.startedWithIndex }, "an agent that had the index and did not read")

        let navigation = store.navigation(for: project.id)
        let model = HarnessModel(page: .knowledge)
        navigation.showsKnowledgeAnalytics = true
        func show(_ recorder: KnowledgeUsageRecorder?, width: CGFloat, scale: CGFloat = 1) {
            stage.show(HarnessRoot(project: project, model: model).environmentObject(store)
                .environment(\.knowledgeUsage, recorder).textScale(scale), size: NSSize(width: width, height: 1000))
        }
        func shots(_ name: String, width: CGFloat, looks: [(suffix: String, appearance: NSAppearance.Name)] = KnowledgeAnalyticsRenderCheck.looks) async {
            for look in looks {
                await stage.shot("analytics-\(Int(width))-\(look.suffix)\(name.isEmpty ? "" : "-" + name)", appearance: look.appearance)
            }
        }
        show(recorder, width: 1760)
        await stage.wait("the docs are ready") { store.docs(of: project.id) != nil }
        await stage.pause(1.5) // the folder watcher has seen the documents

        // MARK: The page with a month of use, each table, at each width

        for width in Self.widths {
            show(recorder, width: width)
            navigation.analyticsTable = .documents
            await stage.settle()
            await shots("", width: width)
            navigation.analyticsTable = .searches
            await stage.settle()
            await shots("searches", width: width)
            navigation.analyticsTable = .agents
            await stage.settle()
            await shots("agents", width: width)
        }

        // MARK: Only the problems, sorted, every row

        show(recorder, width: 1760)
        navigation.showAnalyticsProblems(of: .agents)
        await stage.settle()
        await shots("agents-edited-without-reading", width: 1760)
        navigation.showAnalyticsProblems(of: .searches)
        await stage.settle()
        await shots("searches-still-unanswered", width: 1760, looks: [Self.looks[0]])
        navigation.analyticsProblemsOnly = []
        navigation.analyticsTable = .documents
        navigation.cycleAnalyticsSort(of: .documents, column: KnowledgeAnalyticsColumn.document.rawValue, ascendingFirst: true)
        navigation.analyticsExtraRows[.documents] = 10
        await stage.settle()
        await shots("documents-by-title-all-rows", width: 1760, looks: [Self.looks[0]])
        navigation.analyticsSorts = [:]

        // MARK: A deleted document's row (every row, the report's order), wide and in the narrowest pane

        await stage.settle()
        await shots("documents-deleted-row", width: 1760)
        show(recorder, width: 640)
        await stage.settle()
        await shots("documents-deleted-row", width: 640, looks: [Self.looks[0]])
        show(recorder, width: 1760)
        navigation.analyticsExtraRows = [:]

        // MARK: Other periods

        navigation.analyticsPeriod = .week
        await stage.settle()
        await shots("7-days", width: 1760, looks: [Self.looks[0]])
        show(recorder, width: 900)
        navigation.analyticsPeriod = .all
        await stage.settle()
        await shots("all", width: 900, looks: [Self.looks[0]])
        navigation.analyticsPeriod = .month

        // MARK: Bigger Text

        for width in [CGFloat(900), 640] {
            show(recorder, width: width, scale: 1.4)
            navigation.analyticsTable = .agents
            await stage.settle()
            await shots("agents-bigger-text", width: width, looks: [Self.looks[0]])
            navigation.analyticsTable = .documents
            await stage.settle()
            await shots("bigger-text", width: width, looks: [Self.looks[0]])
        }
        navigation.showAnalyticsProblems(of: .documents)
        await stage.settle()
        await shots("never-opened-bigger-text", width: 640, looks: [Self.looks[0]])
        navigation.analyticsProblemsOnly = []

        // MARK: A document row opens the document; Analytics is where it was on the way back

        navigation.analyticsTable = .searches
        let slug = try XCTUnwrap(report.documents.first?.slug)
        XCTAssertEqual(ProjectDocsLinks.route(DocsLink(projectID: project.id, path: "\(store.folder(of: project.id))/knowledge/\(slug).md"), store: store), .knowledge)
        XCTAssertEqual(navigation.knowledgeSlug, slug)
        XCTAssertFalse(navigation.showsKnowledgeAnalytics, "the document takes the pane")
        navigation.toggleKnowledgeAnalytics()
        XCTAssertEqual(navigation.analyticsTable, .searches)
        navigation.analyticsTable = .documents

        // MARK: Nothing recorded yet, and no recorder

        let empty = KnowledgeUsageRecorder(database: try KnowledgeUsageDatabase(url: scratch.appendingPathComponent("empty.sqlite")))
        for width in Self.widths {
            show(empty, width: width)
            await stage.settle()
            await shots("empty", width: width)
        }
        show(nil, width: 1760)
        await stage.settle()
        await shots("unavailable", width: 1760)
        show(nil, width: 640)
        await stage.settle()
        await shots("unavailable", width: 640, looks: [Self.looks[0]])
    }

    @discardableResult
    private static func git(_ arguments: [String], in directory: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: DocsGit.locateGit() ?? "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationStatus != 0 { throw NSError(domain: "git", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: output]) }
        return output
    }
}
