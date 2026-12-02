import AppKit
import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI
import XCTest
@testable import Orchestrator

/// A headless look at Library ▸ Knowledge ▸ Analytics over rows a running app recorded (the
/// integrated QA of the feature in Orchestrator Lab), where `KnowledgeAnalyticsRenderCheck`
/// shows a made-up month. It reads a COPY of an analytics database and a copy of the
/// project's knowledge documents; the app's own files are never opened.
///
/// Opt-in. It writes `real-<what>-<width>-<theme>.png`:
///
///     cp "<App Support>/OrchestratorLab/kb-analytics.sqlite"* <folder>/      # the app quit, or its WAL copied too
///     ORC_KB_ANALYTICS_REAL_DB=<folder>/kb-analytics.sqlite ORC_KB_ANALYTICS_REAL_PROJECT=<project uuid> \
///     ORC_KB_ANALYTICS_REAL_KNOWLEDGE=<project>/project-docs/knowledge ORC_KB_ANALYTICS_SHOTS_OUT=<folder for the PNGs> \
///     ORCHESTRATOR_APP_SUPPORT_NAMESPACE=OrchestratorTest swift test --filter KnowledgeAnalyticsRealRowsRenderCheck
@MainActor
final class KnowledgeAnalyticsRealRowsRenderCheck: XCTestCase {
    func testRendersRecordedRows() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let out = environment["ORC_KB_ANALYTICS_SHOTS_OUT"], let source = environment["ORC_KB_ANALYTICS_REAL_DB"],
              let id = environment["ORC_KB_ANALYTICS_REAL_PROJECT"].flatMap(UUID.init(uuidString:)),
              let knowledge = environment["ORC_KB_ANALYTICS_REAL_KNOWLEDGE"] else {
            throw XCTSkip("set ORC_KB_ANALYTICS_SHOTS_OUT, ORC_KB_ANALYTICS_REAL_DB, ORC_KB_ANALYTICS_REAL_PROJECT and ORC_KB_ANALYTICS_REAL_KNOWLEDGE")
        }
        let files = FileManager.default
        let stage = try Stage(output: URL(fileURLWithPath: out, isDirectory: true))
        defer { stage.finish() }
        let scratch = files.temporaryDirectory.appendingPathComponent("orc-kb-analytics-real-\(UUID().uuidString.prefix(8))")
        defer { try? files.removeItem(at: scratch) }
        let repo = scratch.appendingPathComponent("project")
        try files.createDirectory(at: repo, withIntermediateDirectories: true)
        for arguments in [["init", "-q", "-b", "main"], ["-c", "user.name=check", "-c", "user.email=check@example.invalid", "commit", "-q", "--allow-empty", "-m", "start"]] {
            try Self.git(arguments, in: repo.path)
        }
        let store = ProjectDocsStore(checkout: DocsCheckout(git: DocsGit(logDirectory: scratch.appendingPathComponent("logs").path)),
                                     settingsDirectory: scratch.appendingPathComponent("settings"), commitsAutomatically: false,
                                     refreshesOnActivate: false)
        // The same id as the project the rows belong to; its folder is a throwaway one.
        let project = RootProject(id: id, cwd: repo.path, customTitle: "recorded", defaultBranch: "main")
        project.refreshIsGitRepo()
        await store.setUp(DocsProject(project))
        XCTAssertNil(store.errors[project.id], store.errors[project.id] ?? "")
        let docs = try XCTUnwrap(store.docs(of: project.id), "set up leaves the docs ready")

        // The project's knowledge documents and the database, both as copies.
        let base = KnowledgeBase(docs: docs)
        try files.createDirectory(at: base.folder, withIntermediateDirectories: true)
        for name in try files.contentsOfDirectory(atPath: knowledge) where name.hasSuffix(".md") {
            try files.copyItem(atPath: (knowledge as NSString).appendingPathComponent(name), toPath: base.folder.appendingPathComponent(name).path)
        }
        let copy = scratch.appendingPathComponent("kb-analytics.sqlite")
        for suffix in ["", "-wal", "-shm"] where files.fileExists(atPath: source + suffix) {
            try files.copyItem(atPath: source + suffix, toPath: copy.path + suffix)
        }
        let recorder = KnowledgeUsageRecorder(database: try KnowledgeUsageDatabase(url: copy))
        let now = Date()
        let report = await recorder.report(project: project.id, docs: docs, period: .days(30), now: now)
        stage.note("recorded rows: \(report.documents.count) documents, \(report.searches.count) queries, \(report.agents.count) agents; totals \(report.totals)")
        XCTAssertFalse(report.isEmpty, "the copy holds rows of this project")

        let navigation = store.navigation(for: project.id)
        let model = HarnessModel(page: .knowledge)
        navigation.showsKnowledgeAnalytics = true
        func show(_ recorder: KnowledgeUsageRecorder, width: CGFloat) {
            stage.show(HarnessRoot(project: project, model: model).environmentObject(store)
                .environment(\.knowledgeUsage, recorder), size: NSSize(width: width, height: 1000))
        }
        func shot(_ name: String, width: CGFloat, dark: Bool = false) async {
            await stage.settle()
            await stage.shot("real-\(name)-\(Int(width))-\(dark ? "dark" : "light")", appearance: dark ? .darkAqua : .aqua)
        }
        show(recorder, width: 1760)
        await stage.wait("the docs are ready") { store.docs(of: project.id) != nil }
        await stage.pause(1.5) // the folder watcher has seen the documents

        // MARK: Each table, each period, the filters, a sort, every row

        for (width, dark) in [(CGFloat(1760), false), (900, true), (640, false)] {
            show(recorder, width: width)
            for table in [KnowledgeAnalyticsTable.documents, .searches, .agents] {
                navigation.analyticsTable = table
                await shot("\(table)", width: width, dark: dark)
            }
        }
        show(recorder, width: 1760)
        for table in [KnowledgeAnalyticsTable.documents, .searches, .agents] {
            navigation.showAnalyticsProblems(of: table)
            await shot("\(table)-problems-only", width: 1760)
        }
        navigation.analyticsProblemsOnly = []
        navigation.analyticsTable = .searches
        navigation.analyticsExtraRows[.searches] = 10
        await shot("searches-every-row", width: 1760)
        navigation.analyticsExtraRows = [:]
        navigation.analyticsTable = .agents
        navigation.cycleAnalyticsSort(of: .agents, column: KnowledgeAnalyticsColumn.codeEdits.rawValue, ascendingFirst: false)
        await shot("agents-by-code-edits", width: 1760)
        navigation.analyticsSorts = [:]
        navigation.analyticsPeriod = .week
        await shot("7-days", width: 1760)
        navigation.analyticsPeriod = .all
        await shot("all", width: 1760)
        navigation.analyticsPeriod = .month

        // MARK: Almost nothing: one agent, one event

        let nearlyEmpty = try KnowledgeUsageDatabase(url: scratch.appendingPathComponent("one-event.sqlite"))
        let session = UUID()
        try nearlyEmpty.noteToolCall(project: project.id, session: session, agent: "the only agent", at: now.addingTimeInterval(-90), isCodeEdit: false)
        try nearlyEmpty.record(KnowledgeUsageEvent(at: now.addingTimeInterval(-60), project: project.id, session: session, agent: "the only agent",
                                                   kind: .search, source: .tool, query: "the only search", hits: [], hitCount: 0))
        let one = KnowledgeUsageRecorder(database: nearlyEmpty)
        for (width, dark) in [(CGFloat(1760), false), (640, true)] {
            show(one, width: width)
            for table in [KnowledgeAnalyticsTable.documents, .searches, .agents] {
                navigation.analyticsTable = table
                await shot("one-event-\(table)", width: width, dark: dark)
            }
        }

        // MARK: A project with no events (the copy holds none for another id)

        let other = RootProject(cwd: repo.path, customTitle: "no events", defaultBranch: "main")
        other.refreshIsGitRepo()
        store.refresh(DocsProject(other))
        await stage.wait("the other project's docs are ready") { store.docs(of: other.id) != nil }
        store.navigation(for: other.id).showsKnowledgeAnalytics = true
        stage.show(HarnessRoot(project: other, model: model).environmentObject(store)
            .environment(\.knowledgeUsage, recorder), size: NSSize(width: 1760, height: 1000))
        await shot("project-with-no-events", width: 1760)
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
