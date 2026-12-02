import XCTest
import OrchestratorShared
@testable import OrchestratorSyntax

/// The view-free highlighter the diff view colors its lines with.
final class SyntaxHighlighterTests: XCTestCase {
    func testColorsEachLineInItsOwnOffsets() {
        let lines = ["let a = 1", "func go() {}"]
        let colors = SyntaxHighlighter.lineColors(lines, language: .swift)
        XCTAssertEqual(colors.count, 2)
        XCTAssertTrue(colors[0].contains { $0.range == 0..<3 && $0.name.hasPrefix("keyword") }, "`let`: \(colors[0])")
        XCTAssertTrue(colors[1].contains { $0.range == 0..<4 && $0.name.hasPrefix("keyword") }, "`func`: \(colors[1])")
        XCTAssertTrue(colors[1].contains { $0.range == 5..<7 && $0.name.hasPrefix("function") }, "`go`: \(colors[1])")
        for runs in colors { for run in runs { XCTAssertNotNil(SyntaxTheme.color(for: run.name), run.name) } }
    }

    func testRunsNeverOverlapAndStayInsideTheLine() {
        let lines = ["# Title", "", "Some `code` and **bold**", "```swift", "let x = 2", "```"]
        let colors = SyntaxHighlighter.lineColors(lines, language: .markdown)
        for (i, runs) in colors.enumerated() {
            var end = 0
            for run in runs {
                XCTAssertGreaterThanOrEqual(run.range.lowerBound, end)
                XCTAssertLessThanOrEqual(run.range.upperBound, (lines[i] as NSString).length)
                end = run.range.upperBound
            }
        }
        XCTAssertFalse(colors[4].isEmpty, "the fenced Swift is injected")
    }

    /// Preloaded colors are kept per layout, so a diff opens colored.
    func testDiffHighlightsAreComputedOnceAndKept() {
        let diff = UnifiedDiff.parse("@@ -1 +1 @@\n-let a = 1\n+let b = 2\n", path: "x.swift")
        let layout = DiffLayout(diff: diff)
        XCTAssertNil(DiffHighlights.shared.cached(layout))
        let runs = DiffHighlights.shared.prewarm(layout)
        XCTAssertFalse(runs.isEmpty)
        XCTAssertEqual(DiffHighlights.shared.cached(layout)?.keys.sorted(), runs.keys.sorted())
        XCTAssertNil(DiffHighlights.shared.cached(DiffLayout(diff: diff)), "a new layout (a reload) is colored afresh")
        XCTAssertTrue(DiffHighlights.shared.prewarm(DiffLayout(diff: UnifiedDiff.parse("@@ -1 +1 @@\n-a\n+b\n", path: "notes.unknownext"))).isEmpty)
    }
}
