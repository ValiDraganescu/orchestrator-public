import AppKit
import OrchestratorCore
import SwiftUI
import WebKit
import XCTest
@testable import Orchestrator

/// The Notes Preview shows a note's screenshots through `MarkdownPreview`: a picture written
/// relative to the note's folder must load from that folder in the rendered page, as a figure
/// with its caption and path.
@MainActor
final class MarkdownPreviewImageTests: XCTestCase {
    func testNotePicturesLoadFromTheNoteFolder() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("orc-md-images-\(UUID().uuidString.prefix(8))/a note")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder.deletingLastPathComponent()) }
        let picture = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4,
                                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
            .representation(using: .png, properties: [:]))
        try picture.write(to: folder.appendingPathComponent("screenshot-1-091500.png"))

        var note = NoteDocument(title: "t")
        note.appendText("Before.", newParagraph: true)
        note.appendImage(file: "screenshot-1-091500.png", caption: "Monitor 1")
        let view = MarkdownPreview(markdown: note.previewMarkdown, filePath: folder.appendingPathComponent("note.md").path, imageActions: true)

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        window.contentView = NSHostingView(rootView: view.frame(width: 600, height: 400))
        window.orderFrontRegardless()
        var found: WKWebView?
        let shown = Date().addingTimeInterval(10)
        while found == nil, Date() < shown {
            window.contentView?.layoutSubtreeIfNeeded()
            found = Self.webView(in: window.contentView)
            if found == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        let web = try XCTUnwrap(found, "the preview's web view is on show")

        let script = """
            JSON.stringify(Array.from(document.querySelectorAll('figure.shot')).map(function (f) {
              var i = f.querySelector('img');
              return { loaded: i.complete && i.naturalWidth === 40, caption: (f.querySelector('figcaption') || {}).textContent,
                       path: decodeURIComponent(new URL(i.src).pathname) };
            }))
            """
        var figures: [[String: Any]] = []
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let json = await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
                web.evaluateJavaScript(script) { value, _ in c.resume(returning: value as? String) }
            }
            figures = (json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [[String: Any]]) ?? []
            if figures.first?["loaded"] as? Bool == true { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(figures.count, 1, "one figure for the one screenshot")
        XCTAssertEqual(figures.first?["loaded"] as? Bool, true, "the picture loaded from the note's folder")
        XCTAssertEqual(figures.first?["caption"] as? String, "Monitor 1")
        XCTAssertEqual(figures.first?["path"] as? String, folder.appendingPathComponent("screenshot-1-091500.png").path)
    }

    private static func webView(in view: NSView?) -> WKWebView? {
        guard let view else { return nil }
        if let web = view as? WKWebView { return web }
        return view.subviews.lazy.compactMap { webView(in: $0) }.first
    }
}
