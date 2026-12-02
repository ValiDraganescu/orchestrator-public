import AppKit
import SwiftTreeSitter
import SwiftTreeSitterLayer
import SwiftUI
import XCTest
@testable import OrchestratorSyntax

/// Runs the real highlighter (Neon on an NSTextView, through `CodeEditor`)
/// and checks every character's color against a direct tree-sitter query of
/// the same text, injections included. A highlighter left painting from a
/// previous file (the "Swift highlighting is broken" bug: another file's
/// colors at the same offsets) or a misaligned edit fails here.
@MainActor
final class HighlightAlignmentTests: XCTestCase {
    // MARK: Samples

    private static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// A real file per language where the repo has one, else a fixture with
    /// the constructs that matter (strings, comments, non-ASCII text).
    private static let files: [SyntaxLanguage: String] = [
        .bash: ".claude/skills/orc-use-audio/say.sh",
        .css: "extension/src/popup/popup.css",
        .dockerfile: "Tests/OrchestratorSecurityTests/Fixtures/inventory/docker/Dockerfile.stages",
        .html: "extension/src/popup/popup.html",
        .javascript: "extension/src/popup/popup.js",
        .json: "extension/package.json",
        .markdown: "CLAUDE.md",
        .swift: "Sources/Orchestrator/Views/Projects/FileTree/FilesViewBar.swift",
        .tsx: ".claude/skills/orc-app-store-screenshots/template/src/app/layout.tsx",
        .typescript: ".claude/skills/orc-app-store-screenshots/template/src/app/api/project/route.ts",
        .yaml: "OrchestratoriOS/project.yml",
    ]

    private static let fixtures: [SyntaxLanguage: String] = [
        .go: """
            // Package relay — non-ASCII on purpose: café.
            package relay

            import "fmt"

            /* Envelope is one frame. */
            type Envelope struct {
            \tStream string `json:"stream"`
            }

            func Greet(name string) string {
            \treturn fmt.Sprintf("héllo, %s", name)
            }
            """,
        .markdownInline: "Some *emphasis*, **bold**, `code` and a [link](https://example.com) — café.\n",
        .python: """
            # Résumé builder — non-ASCII on purpose
            from dataclasses import dataclass

            @dataclass
            class Row:
                name: str
                count: int = 0

                def label(self) -> str:
                    return f"{self.name}: {self.count} → done"

            def main(rows: list[Row]) -> None:
                for row in rows:
                    if row.count > 2:
                        print(row.label())

            """,
        .rust: """
            // Café counter — non-ASCII on purpose
            use std::collections::HashMap;

            #[derive(Debug, Clone)]
            pub struct Counter { counts: HashMap<String, u32> }

            impl Counter {
                pub fn bump(&mut self, key: &str) -> u32 {
                    let entry = self.counts.entry(key.to_string()).or_insert(0);
                    *entry += 1;
                    println!("{key} → {}", *entry);
                    *entry
                }
            }

            """,
        .sql: """
            -- Bookings per day — non-ASCII on purpose: café
            SELECT b.id, b.name, count(*) AS total
            FROM bookings b
            JOIN slots s ON s.booking_id = b.id
            WHERE b.created_at > now() - interval '7 days' AND b.name <> 'Zoë'
            GROUP BY b.id, b.name
            ORDER BY total DESC;

            """,
        .toml: """
            # Workspace — non-ASCII on purpose: café
            [package]
            name = "orchestrator"
            version = "0.4.2"
            authors = ["Zoë <z@example.com>"]

            [dependencies]
            serde = { version = "1", features = ["derive"] }

            """,
    ]

    private func sample(_ language: SyntaxLanguage) throws -> String {
        if let path = Self.files[language] {
            return try String(contentsOf: Self.repo.appendingPathComponent(path), encoding: .utf8)
        }
        return try XCTUnwrap(Self.fixtures[language], "no sample for \(language)")
    }

    // MARK: Expected colors

    /// What the editor should show: the language's highlights plus its
    /// injections (Markdown's inline text and fences, HTML's script and
    /// style), resolved the way Neon does, last token wins.
    private func expectedColors(_ text: String, _ language: SyntaxLanguage) throws -> [NSColor?] {
        // Asked again on every poll of `settle(_:_:)`: one query per text.
        if let hit = expectedCache, hit.text == text, hit.language == language { return hit.colors }
        let colors = try queryColors(text, language)
        expectedCache = (text, language, colors)
        return colors
    }

    private var expectedCache: (text: String, language: SyntaxLanguage, colors: [NSColor?])?

    private func queryColors(_ text: String, _ language: SyntaxLanguage) throws -> [NSColor?] {
        let layer = try LanguageLayer(
            languageConfig: try SyntaxQueries.configuration(for: language),
            configuration: .init(languageProvider: { name in
                SyntaxLanguage.named(name).flatMap { try? SyntaxQueries.configuration(for: $0) }
            })
        )
        layer.replaceContent(with: text)
        let length = (text as NSString).length
        let highlights = try layer.highlights(in: NSRange(location: 0, length: length), provider: text.predicateTextProvider)
        var colors = [NSColor?](repeating: nil, count: length)
        for h in highlights {
            let color = SyntaxTheme.color(for: h.name)
            for i in h.range.location..<min(NSMaxRange(h.range), colors.count) { colors[i] = color }
        }
        return colors
    }

    /// Mismatching characters in `range` (whitespace skipped), with the
    /// first one described.
    private func mismatches(_ textView: NSTextView, _ language: SyntaxLanguage, in range: NSRange? = nil) throws -> (count: Int, first: String?) {
        let ns = textView.string as NSString
        let expected = try expectedColors(textView.string, language)
        let layoutManager = try XCTUnwrap(textView.layoutManager)
        let range = range ?? NSRange(location: 0, length: ns.length)
        var count = 0
        var first: String?
        for i in range.location..<NSMaxRange(range) {
            let char = ns.character(at: i)
            if char == 0x20 || char == 0x0A || char == 0x09 || char == 0x0D { continue }
            let got = layoutManager.temporaryAttribute(.foregroundColor, atCharacterIndex: i, effectiveRange: nil) as? NSColor
            guard got != expected[i] else { continue }
            count += 1
            if first == nil {
                let line = ns.substring(to: i).components(separatedBy: "\n").count
                first = "line \(line) '\(ns.substring(with: NSRange(location: i, length: 1)))' got \(String(describing: got)) want \(String(describing: expected[i]))"
            }
        }
        return (count, first)
    }

    private func visibleRange(_ textView: NSTextView) -> NSRange {
        let layoutManager = textView.layoutManager!
        let glyphs = layoutManager.glyphRange(forBoundingRect: textView.visibleRect, in: textView.textContainer!)
        return layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    // MARK: Harness

    private func settle(_ seconds: Double) {
        autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    }

    /// Runs the main loop until the editor shows `language`'s colors and has
    /// kept them for `quiet` (a late paint from a previous file or a stale
    /// parse must still be caught), or until `timeout`. It asserts nothing:
    /// the caller's check right after it does, so colors that never arrive
    /// or don't stay still fail there. Never a fixed wait: the highlighter
    /// is done in a few ms when the machine is idle and may need seconds
    /// when it is busy.
    private func settle(_ textView: @autoclosure () -> NSTextView?, _ language: SyntaxLanguage, visibleOnly: Bool = true, quiet: Double = 0.25, timeout: Double = 10) {
        let deadline = Date().addingTimeInterval(timeout)
        var alignedSince: Date?
        while Date() < deadline {
            settle(0.02)
            guard let view = textView(),
                  let result = try? mismatches(view, language, in: visibleOnly ? visibleRange(view) : nil),
                  result.count == 0 else { alignedSince = nil; continue }
            if let since = alignedSince {
                if Date().timeIntervalSince(since) >= quiet { return }
            } else {
                alignedSince = Date()
            }
        }
    }

    /// A bare text view tall enough that the whole sample is on screen (Neon
    /// styles only what's visible), for exact whole-file comparisons.
    private func bareTextView(_ text: String) -> (NSTextView, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 8000), styleMask: [.borderless], backing: .buffered, defer: false)
        let textView = NSTextView(usingTextLayoutManager: false)
        textView.isRichText = false
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let scrollView = NSScrollView(frame: window.contentView!.bounds)
        scrollView.documentView = textView
        textView.frame = scrollView.bounds
        window.contentView = scrollView
        textView.font = NSFont.monospacedSystemFont(ofSize: 2, weight: .regular)
        textView.string = text
        return (textView, window)
    }

    /// The real `CodeEditor` in a viewport-sized window, driven the way
    /// `FileViewer` drives it.
    @MainActor
    private final class Host {
        var text: String
        var language: SyntaxLanguage?
        var version = 1
        var reload = 0
        let view: NSHostingView<CodeEditor>
        let window: NSWindow

        init(text: String, language: SyntaxLanguage?) {
            self.text = text
            self.language = language
            view = NSHostingView(rootView: CodeEditor(text: .constant(""), language: nil, documentVersion: 0, fontSize: 13))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = view
            update()
        }

        func update() {
            let binding = Binding(get: { self.text }, set: { self.text = $0 })
            view.rootView = CodeEditor(text: binding, language: language, documentVersion: version, reloadVersion: reload, fontSize: 13)
            view.layoutSubtreeIfNeeded()
        }

        var textView: NSTextView? { Self.find(in: view) }

        private static func find(in view: NSView) -> NSTextView? {
            if let hit = view as? NSTextView { return hit }
            for sub in view.subviews { if let hit = find(in: sub) { return hit } }
            return nil
        }
    }

    // MARK: Tests

    func testEveryLanguageHighlightsAlignedOnOpen() throws {
        for language in SyntaxLanguage.allCases {
            let text = try sample(language)
            let (textView, window) = bareTextView(text)
            let highlighter = CodeEditor.Coordinator.makeHighlighter(for: textView, language: language)
            XCTAssertNotNil(highlighter, "\(language): no highlighter")
            settle(textView, language, visibleOnly: false)
            let colored = try expectedColors(text, language).filter { $0 != nil }.count
            XCTAssertGreaterThan(colored, 0, "\(language): the sample has nothing to color")
            let result = try mismatches(textView, language)
            XCTAssertEqual(result.count, 0, "\(language): \(result.first ?? "")")
            highlighter?.stop()
            _ = window
        }
    }

    /// One editor walks through every language in turn, as clicking around
    /// the file tree does: each file must show only its own colors.
    func testOneEditorThroughEveryLanguageStaysAligned() throws {
        let languages = SyntaxLanguage.allCases.filter { $0 != .markdownInline }
        let host = Host(text: try sample(languages[0]), language: languages[0])
        for (index, language) in languages.enumerated() {
            if index > 0 {
                // FileViewer's order: the document's text and language
                // arrive together (the language follows the loaded path).
                host.text = try sample(language)
                host.language = language
                host.version += 1
                host.update()
            }
            settle(host.textView, language)
            let textView = try XCTUnwrap(host.textView)
            XCTAssertEqual(textView.string, host.text)
            var result = try mismatches(textView, language, in: visibleRange(textView))
            XCTAssertEqual(result.count, 0, "\(language) at the top: \(result.first ?? "")")
            textView.scrollToEndOfDocument(nil)
            settle(textView, language)
            result = try mismatches(textView, language, in: visibleRange(textView))
            XCTAssertEqual(result.count, 0, "\(language) at the end: \(result.first ?? "")")
        }
    }

    /// The new path's language arriving a render before its text (how the
    /// bug was triggered) must not matter either.
    func testLanguageArrivingBeforeTheTextStaysAligned() throws {
        for previous in [SyntaxLanguage.javascript, .markdown] {
            let host = Host(text: try sample(previous), language: previous)
            settle(host.textView, previous)
            host.language = .swift
            host.update()
            settle(0.05)
            host.text = try sample(.swift)
            host.version += 1
            host.update()
            settle(host.textView, .swift)
            let textView = try XCTUnwrap(host.textView)
            let result = try mismatches(textView, .swift, in: visibleRange(textView))
            XCTAssertEqual(result.count, 0, "\(previous) → swift: \(result.first ?? "")")
        }
    }

    func testReloadFromDiskStaysAligned() throws {
        let original = try sample(.swift)
        let host = Host(text: original, language: .swift)
        settle(host.textView, .swift)
        host.text = "// a new first line\n/// a doc comment with é and → in it\n"
            + original.replacingOccurrences(of: "HStack", with: "VStack")
        host.reload += 1
        host.update()
        settle(host.textView, .swift)
        let textView = try XCTUnwrap(host.textView)
        XCTAssertEqual(textView.string, host.text)
        let result = try mismatches(textView, .swift, in: visibleRange(textView))
        XCTAssertEqual(result.count, 0, result.first ?? "")
    }

    func testTypingStaysAligned() throws {
        let host = Host(text: try sample(.swift), language: .swift)
        settle(host.textView, .swift)
        let textView = try XCTUnwrap(host.textView)
        let at = (textView.string as NSString).range(of: "\n\n    var body").location + 1
        textView.setSelectedRange(NSRange(location: at, length: 0))
        textView.insertText("\n", replacementRange: textView.selectedRange())
        settle(0.2)
        textView.insertText("let café = \"→\" // note", replacementRange: textView.selectedRange())
        settle(0.2)
        textView.deleteBackward(nil)
        textView.deleteBackward(nil)
        settle(textView, .swift)
        let result = try mismatches(textView, .swift, in: visibleRange(textView))
        XCTAssertEqual(result.count, 0, result.first ?? "")
    }

    /// Typing over a selection: a replacement of one length by another.
    func testReplacingASelectionStaysAligned() throws {
        let host = Host(text: try sample(.swift), language: .swift)
        settle(host.textView, .swift)
        let textView = try XCTUnwrap(host.textView)
        let word = (textView.string as NSString).range(of: "AppShellTokens.paddingS")
        textView.setSelectedRange(word)
        textView.insertText("4 /* gap */", replacementRange: textView.selectedRange())
        settle(textView, .swift)
        var result = try mismatches(textView, .swift, in: visibleRange(textView))
        XCTAssertEqual(result.count, 0, "shorter: \(result.first ?? "")")
        let short = (textView.string as NSString).range(of: "spacing: 2")
        textView.setSelectedRange(short)
        textView.insertText("spacing: AppShellTokens.paddingS + \"longer\".count", replacementRange: textView.selectedRange())
        settle(textView, .swift)
        result = try mismatches(textView, .swift, in: visibleRange(textView))
        XCTAssertEqual(result.count, 0, "longer: \(result.first ?? "")")
    }

    /// Pasting a large block: big edits reparse in the background.
    func testPastingABlockStaysAligned() throws {
        let original = try sample(.swift)
        let host = Host(text: original, language: .swift)
        settle(host.textView, .swift)
        let textView = try XCTUnwrap(host.textView)
        let at = (textView.string as NSString).range(of: "    var body").location
        textView.setSelectedRange(NSRange(location: at, length: 0))
        let block = (original as NSString).substring(with: NSRange(location: 0, length: 1200)).replacingOccurrences(of: "struct", with: "final class") + "\n"
        textView.insertText(block, replacementRange: textView.selectedRange())
        textView.scrollToBeginningOfDocument(nil)
        settle(textView, .swift)
        let result = try mismatches(textView, .swift, in: visibleRange(textView))
        XCTAssertEqual(result.count, 0, result.first ?? "")
    }

    /// The Neon patches: a stopped, dropped highlighter releases its whole
    /// pipeline instead of leaking it (and its text) on every file switch.
    func testADroppedHighlighterIsReleased() throws {
        let (textView, window) = bareTextView(try sample(.swift))
        weak var weakHighlighter: AnyObject?
        weak var weakClient: AnyObject?
        weak var weakStyler: AnyObject?
        autoreleasepool {
            var highlighter = CodeEditor.Coordinator.makeHighlighter(for: textView, language: .swift)
            let children = Mirror(reflecting: highlighter!).children
            weakHighlighter = highlighter
            weakClient = children.first { $0.label == "client" }?.value as AnyObject?
            weakStyler = children.first { $0.label == "styler" }?.value as AnyObject?
            settle(0.5)
            highlighter?.stop()
            highlighter = nil
            _ = highlighter
        }
        let deadline = Date().addingTimeInterval(10)
        while weakHighlighter != nil || weakStyler != nil || weakClient != nil, Date() < deadline { settle(0.02) }
        XCTAssertNil(weakHighlighter, "highlighter leaked")
        XCTAssertNil(weakStyler, "styler leaked")
        XCTAssertNil(weakClient, "tree-sitter client leaked")
        _ = window
    }
}
