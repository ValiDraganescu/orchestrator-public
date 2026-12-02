import AppKit
import OrchestratorCore
import SwiftUI
import XCTest
@testable import Orchestrator

/// A headless look at the Notes tab's detail in Preview: the real `NotesDetail` in a window that
/// is never on screen, over three fixture notes in a throwaway folder (the user's real notes are
/// never read). The detail is shot at the width it has in a 900pt and a 1440pt window (minus the
/// Notes sidebar's 290pt), light and dark:
///
///     ORC_NOTES_SHOTS_OUT=<folder for the PNGs> ORCHESTRATOR_APP_SUPPORT_NAMESPACE=OrchestratorTest \
///     swift test --filter NotesPreviewRenderCheck
@MainActor
final class NotesPreviewRenderCheck: XCTestCase {
    private static let looks: [(suffix: String, appearance: NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]
    private static let windows: [CGFloat] = [900, 1440]
    private static let sidebar: CGFloat = 290

    func testRendersNotesInPreview() async throws {
        guard let out = ProcessInfo.processInfo.environment["ORC_NOTES_SHOTS_OUT"] else {
            throw XCTSkip("set ORC_NOTES_SHOTS_OUT")
        }
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("orc-notes-render-\(UUID().uuidString.prefix(8))")
        defer { try? files.removeItem(at: root) }
        let store = NoteStore(root: root.path)
        let ids = try NotesFixture.write(into: store)

        let library = NotesLibrary.shared
        library.store = store
        library.reload()
        let stage = try Stage(output: URL(fileURLWithPath: out, isDirectory: true))
        defer { stage.finish() }
        await stage.wait("the fixture notes are listed") { library.notes.count == ids.count }

        let view = NotesDetail().background(Color(nsColor: .windowBackgroundColor), in: Rectangle())
        for window in Self.windows {
            stage.show(view, size: NSSize(width: window - Self.sidebar, height: 900))
            for (name, id) in ids {
                library.selectedID = id
                await stage.settle()
                let html = await stage.js("document.getElementById('c').innerHTML") as? String ?? ""
                XCTAssertFalse(html.isEmpty, "\(name): the page shows the note")
                for look in Self.looks {
                    await stage.shot("notes-\(name)-\(Int(window))-\(look.suffix)", appearance: look.appearance)
                }
                if name == "screenshots" {
                    await stage.waitJS("both pictures loaded from the note's folder",
                                       "Array.from(document.images).filter(function (i) { return i.complete && i.naturalWidth > 0; }).length === 2")
                    _ = await stage.js("window.scrollTo(0, document.documentElement.scrollHeight)")
                    await stage.shot("notes-\(name)-\(Int(window))-dark-end", appearance: .darkAqua)
                    _ = await stage.js("window.scrollTo(0, 0)")
                }
            }
        }
    }
}

/// The three notes the check shows.
enum NotesFixture {
    /// The user's note as they wrote it (`- []` is not task syntax).
    static let objectives = """
    # Note — Mon 17 Nov 2026, 09:12

    my next objectives?

    - [] I am waiting for you to review the invoicing workflow and what should change

    - [] I am monitoring the RwG testing

    3. After noticing the issues ... research a redesign to a workflow based system.

    4. I also need probably 1 day of design research ...

    5. and weather their API key quota is enough for their usage.

    6. And then there is the calling app that has been put a long time on hold

    7
    """

    static let syntax = """
    # Release checklist

    ## Before the cut

    Read the **open issues** first, then the *notes* from last week. See [the release guide](https://example.com/release) or `make gate`.

    - Build
      - Debug
      - Release
        - signed
    - Test

    - [ ] Write the changelog
    - [x] Bump the version

    > Ship small, ship often.

    ```swift
    let answer = 42
    print(answer)
    ```

    | Step | Owner | Done |
    |------|-------|------|
    | Cut  | Ana   | yes  |
    | Tag  | Bo    | no   |

    ### After

    1. Announce
    2. Watch the crash reports
    """

    static func write(into store: NoteStore) throws -> [(String, String)] {
        let base = Date(timeIntervalSince1970: 1_794_000_000)
        var result: [(String, String)] = []
        for (offset, (name, markdown)) in [("objectives", objectives), ("syntax", syntax)].enumerated() {
            let id = try store.create(at: base.addingTimeInterval(Double(offset) * 60))
            try store.saveMarkdown(markdown, id: id)
            result.append((name, id))
        }
        let id = try store.create(at: base.addingTimeInterval(180))
        let folder = store.folder(for: id)
        try picture(color: .systemTeal, label: "Monitor 1").write(to: URL(fileURLWithPath: folder).appendingPathComponent("screenshot-1-091500.png"))
        try picture(color: .systemOrange, label: "Monitor 2").write(to: URL(fileURLWithPath: folder).appendingPathComponent("screenshot-2-091512.png"))
        var doc = NoteDocument(title: "Two screens of the build")
        doc.appendText("The first monitor shows the editor with the failing test.", newParagraph: true)
        doc.appendImage(file: "screenshot-1-091500.png", caption: "Monitor 1 · Studio Display · 09:15:00")
        doc.appendText("And the second one the **log**, right after the crash:", newParagraph: true)
        doc.appendImage(file: "screenshot-2-091512.png", caption: "Monitor 2 · DELL U2720Q · 09:15:12")
        doc.appendText("- check the stack\n- file the issue", newParagraph: true)
        try store.save(doc, id: id)
        result.append(("screenshots", id))
        return result
    }

    /// A 2880×1800 PNG standing in for a screenshot.
    private static func picture(color: NSColor, label: String) throws -> Data {
        let size = NSSize(width: 2880, height: 1800)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { throw CocoaError(.fileWriteUnknown) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGradient(starting: color, ending: color.blended(withFraction: 0.6, of: .black) ?? .black)?.draw(in: NSRect(origin: .zero, size: size), angle: -45)
        NSColor.white.withAlphaComponent(0.9).setFill()
        NSRect(x: 160, y: 1400, width: 2560, height: 200).fill()
        (label as NSString).draw(at: NSPoint(x: 200, y: 700), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 260), .foregroundColor: NSColor.white])
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return png
    }
}
