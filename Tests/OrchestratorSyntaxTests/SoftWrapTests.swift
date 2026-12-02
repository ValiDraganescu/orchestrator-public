import AppKit
import SwiftUI
import XCTest
@testable import OrchestratorSyntax

@MainActor
final class SoftWrapTests: XCTestCase {
    private func columns(_ line: String, markdown: Bool = false) -> Int {
        let text = line as NSString
        return SoftWrap.hangingColumns(in: text, lineRange: NSRange(location: 0, length: text.length), markdown: markdown)
    }

    func testContinuationRowsHangAtTheLinesIndentation() {
        XCTAssertEqual(columns("let a = 1"), 0)
        XCTAssertEqual(columns("    return x"), 4)
        XCTAssertEqual(columns("\treturn x"), 4)
        XCTAssertEqual(columns("  \tx"), 4, "a tab goes to the next stop")
        XCTAssertEqual(columns("- item"), 0, "markers only count in Markdown")
        XCTAssertEqual(columns(String(repeating: " ", count: 60) + "x"), SoftWrap.maxColumns)
    }

    func testMarkdownHangsAfterListAndQuoteMarkers() {
        XCTAssertEqual(columns("- item text", markdown: true), 2)
        XCTAssertEqual(columns("  * nested", markdown: true), 4)
        XCTAssertEqual(columns("12. numbered", markdown: true), 4)
        XCTAssertEqual(columns("3) numbered", markdown: true), 3)
        XCTAssertEqual(columns("- [ ] task", markdown: true), 6)
        XCTAssertEqual(columns("- [x] done", markdown: true), 6)
        XCTAssertEqual(columns("> quoted", markdown: true), 2)
        XCTAssertEqual(columns("> > nested quote", markdown: true), 4)
        XCTAssertEqual(columns("-not a list", markdown: true), 0)
        XCTAssertEqual(columns("2024 was a year", markdown: true), 0)
        XCTAssertEqual(columns("Plain paragraph", markdown: true), 0)
    }

    // MARK: In the editor

    @MainActor
    private final class Host {
        var wraps: Bool
        let text: String
        let language: SyntaxLanguage?
        let view: NSHostingView<CodeEditor>
        let window: NSWindow

        init(text: String, language: SyntaxLanguage?, wraps: Bool) {
            self.text = text
            self.language = language
            self.wraps = wraps
            view = NSHostingView(rootView: CodeEditor(text: .constant(text), language: language, documentVersion: 1, fontSize: 13, wrapsLines: wraps))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
        }

        func set(wraps: Bool) {
            self.wraps = wraps
            view.rootView = CodeEditor(text: .constant(text), language: language, documentVersion: 1, fontSize: 13, wrapsLines: wraps)
            view.layoutSubtreeIfNeeded()
        }

        var textView: NSTextView? { Self.find(in: view) }
        private static func find(in view: NSView) -> NSTextView? {
            if let hit = view as? NSTextView { return hit }
            for sub in view.subviews { if let hit = find(in: sub) { return hit } }
            return nil
        }
    }

    private func settle(_ seconds: Double = 0.5) {
        autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    }

    /// The x of each row of the line containing `needle`.
    private func rowOrigins(_ textView: NSTextView, line needle: String) -> [CGFloat] {
        let layoutManager = textView.layoutManager!
        let text = textView.string as NSString
        let line = text.lineRange(for: text.range(of: needle))
        layoutManager.ensureLayout(forCharacterRange: line)
        let glyphs = layoutManager.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
        var xs: [CGFloat] = []
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in xs.append(used.minX) }
        return xs
    }

    func testWrappedRowsHangAndTogglingBackUnwraps() throws {
        let long = "        let value = compute(" + Array(repeating: "argument", count: 20).joined(separator: ", ") + ")"
        let text = "struct A {\n    func f() {\n" + long + "\n    }\n}\n"
        let host = Host(text: text, language: .swift, wraps: true)
        settle()
        let textView = try XCTUnwrap(host.textView)
        var rows = rowOrigins(textView, line: "let value")
        XCTAssertGreaterThan(rows.count, 2, "the long line wraps")
        let space = (" " as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)]).width
        for x in rows.dropFirst() {
            XCTAssertEqual(x, rows[0] + 8 * space, accuracy: 0.5, "continuation rows hang at the 8-space indent")
        }
        XCTAssertFalse(textView.enclosingScrollView!.hasHorizontalScroller)

        host.set(wraps: false)
        settle()
        rows = rowOrigins(textView, line: "let value")
        XCTAssertEqual(rows.count, 1, "one row per line again")
        XCTAssertTrue(textView.enclosingScrollView!.hasHorizontalScroller)
        XCTAssertGreaterThan(textView.frame.width, 420, "scrolls sideways")
    }

    func testTypingKeepsTheHangUpToDate() throws {
        let long = "short then " + Array(repeating: "words", count: 40).joined(separator: " ")
        let host = Host(text: long + "\n", language: nil, wraps: true)
        settle()
        let textView = try XCTUnwrap(host.textView)
        var rows = rowOrigins(textView, line: "short then")
        XCTAssertEqual(rows.dropFirst().first ?? -1, rows[0], accuracy: 0.5, "no indent, no hang")
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.insertText("    ", replacementRange: textView.selectedRange())
        settle(0.2)
        rows = rowOrigins(textView, line: "short then")
        let space = (" " as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)]).width
        XCTAssertEqual(rows[1], rows[0] + 4 * space, accuracy: 0.5, "indenting the line re-hangs its rows")
    }
}
