import AppKit
import OrchestratorCore
import OrchestratorProjectDocs
import SwiftUI
import WebKit
import XCTest
@testable import Orchestrator

// What the project docs render checks share: the hosted pages and the off-screen window.

// MARK: - The hosted view

@MainActor
final class HarnessModel: ObservableObject {
    @Published var page: ProjectDocsPage

    init(page: ProjectDocsPage) {
        self.page = page
    }
}

/// What `LibraryDetailRouter` does for the three pages, without `AppState`.
struct HarnessRoot: View {
    let project: RootProject
    @ObservedObject var model: HarnessModel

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
final class Stage {
    /// The off-screen window (a check reads its attached sheet).
    let window: NSWindow
    private let output: URL
    private var report: [String] = []
    static let size = NSSize(width: 1760, height: 1000)
    /// The size of the window on show.
    private(set) var size = Stage.size

    init(output: URL) throws {
        self.output = output
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: Stage.size),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    /// Hosts `view` in the window, at `size` (the window is off screen: nothing on screen is resized).
    func show<V: View>(_ view: V, size: NSSize = Stage.size) {
        self.size = size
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
        try? report.joined(separator: "\n").appending("\n").write(to: output.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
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
