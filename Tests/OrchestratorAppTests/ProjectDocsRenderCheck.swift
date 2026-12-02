import AppKit
import OrchestratorCore
import OrchestratorProjectDocs
import SwiftUI
import WebKit
import XCTest
@testable import Orchestrator

/// A headless look at the project docs views: hosts the real gate and pages in a window that
/// is never shown on screen, drives them, and saves screenshots plus a report of what the
/// pages said about themselves (theme, width, styles, anchors).
///
/// Opt-in. It needs two throwaway repositories (never a real project):
///
///     ORC_DOCS_SHOTS_FRESH=<repo with no docs> ORC_DOCS_SHOTS_LEGACY=<repo whose main tracks docs/> \
///     ORC_DOCS_SHOTS_OUT=<folder for the PNGs> ORCHESTRATOR_APP_SUPPORT_NAMESPACE=OrchestratorTest \
///     swift test --filter ProjectDocsRenderCheck
///
/// `FeaturesRenderCheck` (its own file) does the same for the Features page and its comments.
///
/// Optional: `ORC_DOCS_SHOTS_FEATURE` (a feature with `how-it-works.html` and design screens).
@MainActor
final class ProjectDocsRenderCheck: XCTestCase {
    func testRendersTheGateAndThePages() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let out = environment["ORC_DOCS_SHOTS_OUT"], let legacyPath = environment["ORC_DOCS_SHOTS_LEGACY"],
              let freshPath = environment["ORC_DOCS_SHOTS_FRESH"] else {
            throw XCTSkip("set ORC_DOCS_SHOTS_OUT, ORC_DOCS_SHOTS_LEGACY and ORC_DOCS_SHOTS_FRESH")
        }
        let featureID = environment["ORC_DOCS_SHOTS_FEATURE"] ?? "analytics-v3"
        let stage = try RenderStage(output: URL(fileURLWithPath: out, isDirectory: true))
        defer { stage.finish() }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("orc-docs-render-\(UUID().uuidString.prefix(8))")
        let store = ProjectDocsStore(checkout: DocsCheckout(git: DocsGit(logDirectory: scratch.appendingPathComponent("logs").path)),
                                     settingsDirectory: scratch.appendingPathComponent("settings"), refreshesOnActivate: false)

        // MARK: A project with no docs

        let fresh = RootProject(cwd: freshPath, customTitle: "fresh")
        fresh.refreshIsGitRepo()
        let freshModel = RenderHarnessModel(page: .features)
        stage.show(RenderHarnessRoot(project: fresh, model: freshModel).environmentObject(store))
        await stage.wait("the fresh project reads not set up") { store.states[fresh.id] == .notSetUp }
        await stage.shot("01-gate-not-set-up-light", appearance: .aqua)
        await stage.shot("02-gate-not-set-up-dark", appearance: .darkAqua)
        await store.setUp(DocsProject(fresh))
        XCTAssertNil(store.errors[fresh.id])
        await stage.wait("set up makes the fresh project ready") { store.docs(of: fresh.id) != nil }
        await stage.shot("03-after-set-up-empty-features", appearance: .aqua)
        stage.note("set up: \(freshPath)/project-docs on \(try Self.git(["symbolic-ref", "--short", "HEAD"], in: freshPath + "/project-docs"))")

        // MARK: A project whose main branch tracks docs/

        let legacy = RootProject(cwd: legacyPath, customTitle: "legacy", defaultBranch: "main")
        legacy.refreshIsGitRepo()
        let model = RenderHarnessModel(page: .knowledge)
        let navigation = store.navigation(for: legacy.id)
        stage.show(RenderHarnessRoot(project: legacy, model: model).environmentObject(store))
        await stage.wait("the legacy project reads legacy") { store.states[legacy.id] == .legacyFolderOnMain }
        await stage.shot("04-gate-migrate-light", appearance: .aqua)
        await stage.shot("05-gate-migrate-dark", appearance: .darkAqua)

        // A refusal, shown as it is: the main checkout is on another branch.
        _ = try Self.git(["checkout", "-q", "old-feature"], in: legacyPath)
        await store.migrate(DocsProject(legacy))
        XCTAssertEqual(store.errors[legacy.id], DocsCheckoutError.notOnDefaultBranch(current: "old-feature", defaultBranch: "main").errorDescription)
        await stage.shot("06-gate-migrate-refused", appearance: .aqua)
        _ = try Self.git(["checkout", "-q", "main"], in: legacyPath)

        await store.migrate(DocsProject(legacy))
        XCTAssertNil(store.errors[legacy.id], store.errors[legacy.id] ?? "")
        let docs = try XCTUnwrap(store.docs(of: legacy.id), "migrate leaves the docs ready")
        let migration = try XCTUnwrap(store.migrations[legacy.id])
        XCTAssertEqual(migration.branchesStillTracking, ["old-feature"])
        stage.note("migrated: removal commit \(migration.removalCommit.prefix(8)) on \(migration.defaultBranch); still tracking: \(migration.branchesStillTracking)")
        // The profile a migrated project gets: its own tokens, its design folder served.
        try "---\ntokens: shared/design/tokens.css\nserve: [shared/design]\n---\n# Project\n"
            .write(to: docs.appendingPathComponent(DocsProfile.fileName), atomically: true, encoding: .utf8)

        // MARK: Knowledge: a Markdown document, and a link followed

        let documents = KnowledgeBase(docs: docs).documents()
        let source = try XCTUnwrap(documents.first { doc in doc.links.contains { $0.path == "glossary.md" && !$0.anchor.isEmpty } },
                                   "a document that links to a glossary heading")
        let link = try XCTUnwrap(source.links.first { $0.path == "glossary.md" && !$0.anchor.isEmpty })
        navigation.knowledgeSlug = source.slug
        await stage.settle()
        await stage.shot("07-knowledge-after-migrate-notice", appearance: .aqua)
        store.dismissMigration(legacy.id)
        await stage.settle()
        await stage.shot("08-knowledge-markdown-light", appearance: .aqua)
        let headingIDs = await stage.js("Array.from(document.querySelectorAll('h1[id],h2[id],h3[id]')).length") as? Int ?? 0
        XCTAssertGreaterThan(headingIDs, 0, "headings carry ids")
        let tokens = await stage.js("getComputedStyle(document.documentElement).getPropertyValue('--color-surface').trim()") as? String ?? ""
        XCTAssertFalse(tokens.isEmpty, "the project's tokens reached the Markdown page")
        stage.note("knowledge/\(source.slug).md: \(headingIDs) headings with ids, --color-surface = \(tokens)")

        let clicked = await stage.js("(function(){var a=document.querySelector('a[href=\"\(link.href)\"]'); if(!a) return false; a.click(); return true;})()") as? Bool
        XCTAssertEqual(clicked, true, "the page has the link \(link.href)")
        await stage.wait("the link opens the glossary") { navigation.knowledgeSlug == "glossary" }
        await stage.settle()
        let top = await stage.js("(function(){var e=document.getElementById('\(link.anchor)'); return e ? Math.round(e.getBoundingClientRect().top) : -9999;})()") as? Int ?? -9999
        let scrolled = await stage.js("Math.round(window.scrollY)") as? Int ?? 0
        XCTAssertTrue((-2...60).contains(top), "the heading #\(link.anchor) is at the top after the link (top = \(top))")
        stage.note("followed \(link.href) from \(source.slug): now on glossary, #\(link.anchor) at y=\(top), scrollY=\(scrolled)")
        await stage.shot("09-knowledge-link-followed-light", appearance: .aqua)
        await stage.shot("10-knowledge-link-followed-dark", appearance: .darkAqua)

        // A link into a feature folder switches to the Features page.
        if let crossing = documents.first(where: { doc in doc.links.contains { $0.path.hasPrefix("../features/") } }),
           let crossLink = crossing.links.first(where: { $0.path.hasPrefix("../features/") }) {
            navigation.knowledgeSlug = crossing.slug
            await stage.settle()
            _ = await stage.js("(function(){var a=document.querySelector('a[href=\"\(crossLink.href)\"]'); if(a) a.click();})()")
            await stage.wait("a link into features/ shows the Features page") { model.page == .features }
            await stage.settle()
            stage.note("followed \(crossLink.href) from \(crossing.slug): Features, feature \(navigation.featureID ?? "-"), file \(navigation.featureFiles[navigation.featureID ?? ""] ?? navigation.tab(of: navigation.featureID ?? "") ?? "-")")
            await stage.shot("11-link-from-knowledge-into-a-feature", appearance: .aqua)
        }

        // MARK: Features: how it works, design screens at two widths, a Markdown tab

        model.page = .features
        navigation.featureID = featureID
        navigation.pick(tab: "how", of: featureID)
        navigation.pendingAnchor = nil
        for (name, theme, appearance) in [("12-how-it-works-light", DocsTheme.light, NSAppearance.Name.aqua),
                                          ("13-how-it-works-dark", DocsTheme.dark, NSAppearance.Name.darkAqua)] {
            navigation.pageTheme = theme
            await stage.settle()
            await stage.checkPage(name, theme: theme.rawValue, width: nil)
            await stage.shot(name, appearance: appearance)
        }
        let figures = await stage.js("document.querySelectorAll('svg').length") as? Int ?? 0
        XCTAssertGreaterThan(figures, 0, "how it works draws its figures (diagram.js ran)")

        navigation.pick(tab: "design", of: featureID)
        for (name, width, theme, appearance) in [
            ("14-design-1440-light", DocsContentWidth.desktop, DocsTheme.light, NSAppearance.Name.aqua),
            ("15-design-1440-dark", .desktop, .dark, .darkAqua),
            ("16-design-390-light", .phone, .light, .aqua),
            ("17-design-390-dark", .phone, .dark, .darkAqua),
        ] {
            navigation.designWidth = width
            navigation.pageTheme = theme
            await stage.settle()
            await stage.checkPage(name, theme: theme.rawValue, width: width.rawValue)
            await stage.shot(name, appearance: appearance)
        }
        // The theme override is the page's own: a dark page in a light window.
        navigation.designWidth = .laptop
        await stage.settle()
        await stage.checkPage("18-design-1280-dark-page-light-window", theme: "dark", width: 1280)
        await stage.shot("18-design-1280-dark-page-light-window", appearance: .aqua)
        navigation.pageTheme = .system
        navigation.designWidth = .fill

        navigation.pick(tab: "decisions", of: featureID)
        await stage.settle()
        await stage.shot("19-feature-markdown-tab-light", appearance: .aqua)

        // MARK: Issues

        model.page = .issues
        await stage.settle()
        if let row = IssueTracker(docs: docs).rows().first(where: { IssueTracker(docs: docs).thread(id: $0.id) != nil }) {
            navigation.issueID = row.id
            await stage.settle()
        }
        await stage.shot("20-issues-light", appearance: .aqua)

        // A change on disk reaches the page (the revision counter), without a relaunch.
        model.page = .knowledge
        navigation.knowledgeSlug = "glossary"
        navigation.pendingAnchor = nil
        await stage.settle()
        let glossary = docs.appendingPathComponent("knowledge/glossary.md")
        let text = try String(contentsOf: glossary, encoding: .utf8)
        try (text + "\n\n## Render check marker\n\nAdded while the page was open.\n").write(to: glossary, atomically: true, encoding: .utf8)
        await stage.waitJS("an edit on disk shows in the open page", "!!document.getElementById('render-check-marker')")
        stage.note("live reload: a heading appended to knowledge/glossary.md appeared in the open page")
    }

    static func git(_ arguments: [String], in directory: String) throws -> String {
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

// MARK: - The hosted view

@MainActor
private final class RenderHarnessModel: ObservableObject {
    @Published var page: ProjectDocsPage

    init(page: ProjectDocsPage) {
        self.page = page
    }
}

/// What `LibraryDetailRouter` does for the three pages, without `AppState`.
private struct RenderHarnessRoot: View {
    let project: RootProject
    @ObservedObject var model: RenderHarnessModel

    var body: some View {
        Group {
            switch model.page {
            case .features:
                ProjectDocsGate(project: project, page: .features, onShow: { model.page = $0 }) { FeaturesPage(project: project, docs: $0) }
            case .knowledge:
                ProjectDocsGate(project: project, page: .knowledge, onShow: { model.page = $0 }) { KnowledgePage(project: project, docs: $0) }
            case .issues:
                ProjectDocsGate(project: project, page: .issues, onShow: { model.page = $0 }) { IssuesPage(project: project, docs: $0) }
            case .tree:
                ProjectDocsGate(project: project, page: .tree, onShow: { model.page = $0 }) { ProjectTreePage(project: project, docs: $0) }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor), in: Rectangle())
    }
}

// MARK: - The stage

/// A window kept off every screen, its screenshots, and the report.
@MainActor
final class RenderStage {
    private let window: NSWindow
    private let output: URL
    private let reportName: String
    private var report: [String] = []
    /// The size the hosted view is laid out at; `show` again after changing it.
    var size = NSSize(width: 1760, height: 1000)

    init(output: URL, reportName: String = "report.txt") throws {
        self.output = output
        self.reportName = reportName
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: NSSize(width: 1760, height: 1000)),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    func show<V: View>(_ view: V) {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        window.setContentSize(size)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()
    }

    func note(_ line: String) {
        report.append(line)
        print("render-check: \(line)")
    }

    func finish() {
        try? report.joined(separator: "\n").appending("\n").write(to: output.appendingPathComponent(reportName), atomically: true, encoding: .utf8)
        window.orderOut(nil)
    }

    func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func wait(_ what: String, seconds: Double = 60, until condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { await pause(0.05) }
        XCTAssertTrue(condition(), what)
    }

    func waitJS(_ what: String, _ script: String, seconds: Double = 20) async {
        let deadline = Date().addingTimeInterval(seconds)
        var met = false
        while !met, Date() < deadline {
            met = (await js(script) as? Bool) ?? false
            if !met { await pause(0.1) }
        }
        XCTAssertTrue(met, what)
    }

    /// The web views on show, front first.
    private var webViews: [WKWebView] {
        var found: [WKWebView] = []
        func walk(_ view: NSView) {
            if let web = view as? WKWebView, !web.isHiddenOrHasHiddenAncestor { found.append(web) }
            view.subviews.forEach(walk)
        }
        if let root = window.contentView { walk(root) }
        return found
    }

    /// Lets SwiftUI apply a change, then waits for every web view on show to finish loading.
    func settle() async {
        await pause(0.35)
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            let views = webViews
            var ready = !views.contains { $0.isLoading }
            if ready {
                for view in views where (await evaluate("document.readyState", in: view) as? String) != "complete" { ready = false }
            }
            if ready { break }
            await pause(0.1)
        }
        await pause(0.5)
    }

    private func evaluate(_ script: String, in view: WKWebView) async -> Any? {
        await withCheckedContinuation { continuation in
            view.evaluateJavaScript(script) { value, _ in continuation.resume(returning: value) }
        }
    }

    /// Both appearances of what is on show: `<name>-light.png` and `<name>-dark.png`.
    func shots(_ name: String) async {
        await shot("\(name)-light", appearance: .aqua)
        await shot("\(name)-dark", appearance: .darkAqua)
    }

    /// Runs JavaScript in the web view on show.
    func js(_ script: String) async -> Any? {
        guard let view = webViews.first else { return nil }
        return await evaluate(script, in: view)
    }

    /// What an HTML page says about itself, checked and noted.
    func checkPage(_ name: String, theme: String, width: Int?) async {
        let facts = await js("""
        JSON.stringify({
          theme: document.documentElement.getAttribute('data-theme'),
          width: window.innerWidth,
          background: getComputedStyle(document.body).backgroundColor,
          sheets: Array.from(document.styleSheets).map(function (s) { var n = 0; try { n = s.cssRules.length; } catch (e) {} return (s.href || 'inline').split('/').slice(-2).join('/') + ':' + n; }),
          title: document.title
        })
        """) as? String ?? "{}"
        let parsed = (try? JSONSerialization.jsonObject(with: Data(facts.utf8))) as? [String: Any] ?? [:]
        XCTAssertEqual(parsed["theme"] as? String, theme, "\(name): data-theme")
        if let width { XCTAssertEqual(parsed["width"] as? Int, width, "\(name): laid out at the asked width") }
        let sheets = parsed["sheets"] as? [String] ?? []
        XCTAssertTrue(sheets.contains { $0.hasPrefix("app/page.css:") && !$0.hasSuffix(":0") }, "\(name): page.css came from the bundle (\(sheets))")
        XCTAssertTrue(sheets.contains { $0.hasPrefix("design/tokens.css:") && !$0.hasSuffix(":0") }, "\(name): the project's tokens were served (\(sheets))")
        note("\(name): \(facts)")
    }

    /// Saves what the window shows: the SwiftUI layer, with each web view's own snapshot over it.
    func shot(_ name: String, appearance: NSAppearance.Name) async {
        window.appearance = NSAppearance(named: appearance)
        await settle()
        await capture(name)
    }

    /// `shot` without the wait, for something that passes (a flash).
    func quickShot(_ name: String, appearance: NSAppearance.Name) async {
        if window.appearance?.name != appearance {
            window.appearance = NSAppearance(named: appearance)
            await pause(0.25)
        }
        await capture(name)
    }

    private func capture(_ name: String) async {
        guard let root = window.contentView else { return }
        root.layoutSubtreeIfNeeded()
        guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return XCTFail("no bitmap for \(name)") }
        root.cacheDisplay(in: root.bounds, to: rep)
        let image = NSImage(size: root.bounds.size)
        image.addRepresentation(rep)
        for view in webViews {
            let snapshot: NSImage? = await withCheckedContinuation { continuation in
                view.takeSnapshot(with: nil) { image, _ in continuation.resume(returning: image) }
            }
            guard let snapshot else {
                XCTFail("\(name): a web view gave no snapshot")
                continue
            }
            let frame = view.convert(view.bounds, to: root)
            let target = root.isFlipped ? NSRect(x: frame.minX, y: root.bounds.height - frame.maxY, width: frame.width, height: frame.height) : frame
            image.lockFocus()
            NSBezierPath(rect: root.bounds).setClip()
            snapshot.draw(in: target)
            image.unlockFocus()
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return XCTFail("no PNG for \(name)") }
        let file = output.appendingPathComponent("\(name).png")
        do { try png.write(to: file) } catch { XCTFail("\(name): \(error)") }
        note("shot \(file.lastPathComponent) (\(webViews.count) web view\(webViews.count == 1 ? "" : "s"))")
    }
}
