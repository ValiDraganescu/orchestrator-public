import AppKit
import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI
import XCTest
@testable import Orchestrator

/// The Analytics page reads the report only while it is really on screen: which layer of the
/// window is in front (`ContentView.layerIsShown`), and what the page does when it is not.
@MainActor
final class KnowledgeAnalyticsVisibilityTests: XCTestCase {
    /// The app's tabs (OrchestratorCore has an `AppTab` of its own).
    private typealias AppTab = Orchestrator.AppTab

    func testOnlyTheTabInFrontIsShown() {
        // Projects in front.
        XCTAssertTrue(ContentView.layerIsShown(.projects, sidebarTab: .projects, currentTab: .projects))
        // Another sidebar tab covers the Projects layer.
        for other in [AppTab.notes, .passwords, .security] {
            XCTAssertFalse(ContentView.layerIsShown(.projects, sidebarTab: other, currentTab: other), "\(other)")
            XCTAssertTrue(ContentView.layerIsShown(other, sidebarTab: other, currentTab: other), "\(other)")
        }
        // A tab without a sidebar covers the split view, which still holds Projects.
        for other in [AppTab.servers, .assistant, .pullRequests, .audio] {
            XCTAssertFalse(ContentView.layerIsShown(.projects, sidebarTab: .projects, currentTab: other), "\(other)")
        }
    }

    /// Switches the hosted page between hidden and shown, as `ContentView`'s layer does.
    private final class Screen: ObservableObject {
        @Published var shown = false
    }

    private struct Host: View {
        @ObservedObject var screen: Screen
        let page: KnowledgeAnalyticsPage

        var body: some View {
            page.environment(\.screenIsShown, screen.shown)
        }
    }

    func testAHiddenPageReadsNothingAndReadsWhenItShows() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("orc-kb-analytics-shown-\(UUID().uuidString.prefix(8))")
        let docs = folder.appendingPathComponent("project-docs")
        try files.createDirectory(at: docs.appendingPathComponent("knowledge"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let project = UUID()
        let database = try KnowledgeUsageDatabase(url: folder.appendingPathComponent("kb-analytics.sqlite"))
        for event in KnowledgeAnalyticsFixture(project: project, now: Date()).events { try database.record(event) }
        let recorder = KnowledgeUsageRecorder(database: database)
        let store = ProjectDocsStore(checkout: DocsCheckout(git: DocsGit(logDirectory: folder.appendingPathComponent("logs").path)),
                                     settingsDirectory: folder.appendingPathComponent("settings"), commitsAutomatically: false,
                                     refreshesOnActivate: false)
        let navigation = store.navigation(for: project)
        let model = KnowledgeAnalyticsModel()
        let screen = Screen()
        let page = KnowledgeAnalyticsPage(projectID: project, docs: docs, navigation: navigation, revision: 0, model: model)

        _ = NSApplication.shared
        let size = NSSize(width: 900, height: 700)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Host(screen: screen, page: page).environmentObject(store)
            .environment(\.knowledgeUsage, recorder).frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        // Hidden: mounted, and nothing is read. Not on another period or a Refresh either.
        try await Task.sleep(nanoseconds: 600_000_000)
        navigation.analyticsPeriod = .week
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(model.loads, 0, "a hidden page never asks for the report")
        XCTAssertEqual(model.content, .loading)
        XCTAssertEqual(model.generation, 0)

        // In front again: it reads once, for the period picked meanwhile.
        screen.shown = true
        let deadline = Date().addingTimeInterval(20)
        while model.generation == 0, Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
        guard case .ready(let summary) = model.content else { return XCTFail("\(model.content)") }
        XCTAssertFalse(summary.isEmpty)
        XCTAssertEqual(model.loads, 1)

        // Hidden again: a new period is not read until it shows.
        screen.shown = false
        try await Task.sleep(nanoseconds: 300_000_000)
        navigation.analyticsPeriod = .all
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(model.loads, 1)
    }
}
