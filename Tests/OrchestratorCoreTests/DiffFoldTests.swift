import AppKit
import XCTest
@testable import OrchestratorCore
import SwiftTerm

/// Claude Code's edit diffs fold at display time (`ClaudeDiffFolder`, the
/// vendored SwiftTerm's `RowFolding`): the buffer keeps every row, the view
/// shows the tool and summary rows with a label instead of the diff.
@MainActor
final class DiffFoldTests: XCTestCase {
    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: TerminalDiffFolding.key)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: TerminalDiffFolding.key)
        super.tearDown()
    }

    private let edit = [
        "⏺ Update(app.py)",
        "  ⎿  Added 2 lines, removed 1 line",
        "       1 -def greet(name):",
        "       1 +def welcome(name):",
        "       2      print(name)",
        "       3 +    return name",
        "",
        "⏺ Done. greet is now welcome.",
    ]

    private func terminal(height: CGFloat = 300) -> TerminalHostView {
        let view = TerminalHostView(frame: NSRect(x: 0, y: 0, width: 800, height: height))
        view.getTerminal().changeScrollback(50_000)
        return view
    }

    private func feed(_ view: TerminalHostView, _ text: String) {
        view.dataReceived(slice: Array(text.utf8)[...])
    }

    private func feed(_ view: TerminalHostView, lines: [String]) {
        feed(view, lines.joined(separator: "\r\n") + "\r\n")
    }

    /// The display rows up to the last non-blank one.
    private func shown(_ view: TerminalHostView) -> [String] {
        var rows = view.getTerminal().displayedRows()
        while rows.last?.isEmpty == true { rows.removeLast() }
        return rows
    }

    private func bufferRows(_ view: TerminalHostView) -> [String] {
        let terminal = view.getTerminal()
        var rows: [String] = []
        var row = terminal.buffer.totalLinesTrimmed
        while let line = terminal.getScrollInvariantLine(row: row) {
            rows.append(line.translateToString(trimRight: true))
            row += 1
        }
        while rows.last?.isEmpty == true { rows.removeLast() }
        return rows
    }

    func testClassifiesClaudeRows() {
        XCTAssertEqual(ClaudeDiffFolder.kind(of: "⏺ Update(app.py)"), .tool)
        XCTAssertEqual(ClaudeDiffFolder.kind(of: "⏺ Write(Sources/New.swift)"), .tool)
        XCTAssertEqual(ClaudeDiffFolder.kind(of: "● Update(app.py)"), .tool)
        XCTAssertEqual(ClaudeDiffFolder.kind(of: "⏺ Read(app.py)"), .other, "only the tools that write")
        XCTAssertEqual(ClaudeDiffFolder.kind(of: "⏺ Done. I updated app.py"), .other)
        XCTAssertEqual(ClaudeDiffFolder.kind(of: "  ⎿  Added 4 lines, removed 4 lines"), .summary)
        XCTAssertEqual(ClaudeDiffFolder.kind(of: "       1 -def greet(name):"), .indented)
        XCTAssertEqual(ClaudeDiffFolder.kind(of: "        3"), .indented, "a context row with no text")
        XCTAssertEqual(ClaudeDiffFolder.kind(of: ""), .other)
        XCTAssertEqual(ClaudeDiffFolder.kind(of: "  Read 1 file (ctrl+o to expand)"), .other)
    }

    func testFoldsTheDiffAndKeepsTheBuffer() {
        let view = terminal()
        feed(view, lines: edit)
        XCTAssertEqual(shown(view), [
            "⏺ Update(app.py)",
            "  ⎿  Added 2 lines, removed 1 line  ▸ show diff (4 lines)",
            "",
            "⏺ Done. greet is now welcome.",
        ])
        XCTAssertEqual(bufferRows(view), edit, "the program's buffer is untouched")
    }

    func testFoldsADiffShownUnderAnotherTool() {
        // Claude Code shows the diff of a file a Bash command changed under
        // that command's output, behind an `Updated <path> (+N -M)` row.
        XCTAssertEqual(ClaudeDiffFolder.kind(of: "  ⎿  Updated Package.swift (+29 -17)"), .change)
        XCTAssertEqual(ClaudeDiffFolder.kind(of: "     Created Sources/New.swift (+12 -0)"), .change)
        XCTAssertEqual(ClaudeDiffFolder.kind(of: "  ⎿  Updated 3 files"), .summary, "no counts: not a diff header")
        let lines = [
            "⏺ Bash(python3 edit.py)",
            "  ⎿  3",
            "     core-file: 15s",
            "  ⎿  Updated Package.swift (+2 -1)",
            "        9  let mode = .v5",
            "       10 -let a = 1",
            "       10 +let a = 2",
            "       11 +let b = 3",
            "",
            "⏺ Done.",
        ]
        let view = terminal()
        feed(view, lines: lines)
        XCTAssertEqual(shown(view), [
            "⏺ Bash(python3 edit.py)",
            "  ⎿  3",
            "     core-file: 15s",
            "  ⎿  Updated Package.swift (+2 -1)  ▸ show diff (4 lines)",
            "",
            "⏺ Done.",
        ])
        XCTAssertEqual(bufferRows(view), lines)
    }

    func testAnUpdateWhoseSummaryIsAChangeRowFolds() {
        let lines = [
            "⏺ Update(app.py)",
            "  ⎿  Updated app.py (+1 -1)",
            "       1 -a",
            "       1 +b",
        ]
        let view = terminal()
        feed(view, lines: lines)
        XCTAssertEqual(shown(view), [
            "⏺ Update(app.py)",
            "  ⎿  Updated app.py (+1 -1)  ▸ show diff (2 lines)",
        ])
    }

    func testClickTogglesAFold() {
        let view = terminal()
        feed(view, lines: edit)
        let terminal = view.getTerminal()
        XCTAssertTrue(terminal.isFoldSummary(displayRow: 1))
        XCTAssertFalse(terminal.toggleFold(atDisplayRow: 0), "the tool row isn't the summary")
        XCTAssertTrue(terminal.toggleFold(atDisplayRow: 1))
        XCTAssertEqual(shown(view), [
            "⏺ Update(app.py)",
            "  ⎿  Added 2 lines, removed 1 line  ▾ hide diff",
        ] + edit[2...])
        terminal.toggleFold(atDisplayRow: 1)
        XCTAssertEqual(shown(view).count, 4)
    }

    func testAnExpandedFoldStaysOpenWhenClaudeRepaintsIt() {
        let view = terminal()
        feed(view, lines: edit)
        view.getTerminal().toggleFold(atDisplayRow: 1)
        // Claude moves up and rewrites the tool row's bullet in place.
        feed(view, "\u{1b}[9A\r⏺ Update(app.py)\u{1b}[9B\r")
        XCTAssertEqual(shown(view).count, edit.count, "still expanded")
    }

    func testRepaintsInPlaceKeepTheFold() {
        let view = terminal()
        // The diff arrives in Claude's live region, then it redraws those
        // rows (cursor up, erase, rewrite) as the turn goes on.
        feed(view, lines: Array(edit[0..<6]))
        XCTAssertEqual(shown(view).count, 2)
        feed(view, "\u{1b}[6A\r\u{1b}[2K⏺ Update(app.py)\r\n\u{1b}[2K  ⎿  Added 2 lines, removed 1 line\u{1b}[5B\r")
        feed(view, lines: ["", "⏺ Done. greet is now welcome."])
        XCTAssertEqual(shown(view), [
            "⏺ Update(app.py)",
            "  ⎿  Added 2 lines, removed 1 line  ▸ show diff (4 lines)",
            "",
            "⏺ Done. greet is now welcome.",
        ])
    }

    func testAPermissionPromptDiffIsNeverFolded() {
        let view = terminal()
        let prompt = [
            " Edit file",
            " app.py",
            "       1 -def greet(name):",
            "       1 +def welcome(name):",
            " Do you want to make this edit to app.py?",
        ]
        feed(view, lines: prompt)
        XCTAssertEqual(shown(view), prompt)
    }

    func testFindSearchesTheFoldedRows() {
        let view = terminal()
        feed(view, lines: edit)
        view.showFindBar()
        XCTAssertEqual(shown(view), edit, "folds open while the bar shows")
        view.closeFindBar()
        XCTAssertEqual(shown(view).count, 4)
    }

    func testTheMenuSwitchTurnsFoldingOff() {
        let view = terminal()
        feed(view, lines: edit)
        TerminalDiffFolding.isEnabled = false
        XCTAssertEqual(shown(view), edit)
        TerminalDiffFolding.isEnabled = true
        XCTAssertEqual(shown(view).count, 4)
    }

    func testTheBottomRowsStayPutWithFoldsInScrollback() {
        let view = terminal()
        let terminal = view.getTerminal()
        var lines: [String] = []
        for n in 0..<10 { lines += edit.map { $0.replacingOccurrences(of: "app.py", with: "f\(n).py") } }
        lines += (0..<40).map { "line \($0)" }
        feed(view, lines: lines)
        let rows = terminal.rows
        let display = terminal.displayedRows()
        XCTAssertEqual(display.count, lines.count + 1 - 10 * 4, "every diff folded")
        XCTAssertEqual(Array(display.suffix(rows)), Array((bufferRows(view) + [""]).suffix(rows)),
                       "the screen shows the same bottom rows as the buffer")
        XCTAssertEqual(terminal.displayTopRow, display.count - rows, "following the bottom")
    }

    func testScrollingUpStaysOnTheSameRowsAsOutputArrives() {
        let view = terminal()
        let terminal = view.getTerminal()
        var lines: [String] = []
        for n in 0..<10 { lines += edit.map { $0.replacingOccurrences(of: "app.py", with: "f\(n).py") } }
        lines += (0..<40).map { "line \($0)" }
        feed(view, lines: lines)
        view.scrollTo(row: 5)
        let top = terminal.displayedRows()[terminal.displayTopRow]
        feed(view, lines: (0..<20).map { "more \($0)" })
        XCTAssertEqual(terminal.displayedRows()[terminal.displayTopRow], top, "the viewport didn't move")
        view.getTerminal().toggleFold(atDisplayRow: terminal.displayTopRow + 1)
        XCTAssertEqual(terminal.displayedRows()[terminal.displayTopRow], top, "expanding below the top keeps it")
    }

    func testAShortSessionShowsFromTheTop() {
        let view = terminal(height: 600)
        feed(view, lines: edit)
        let terminal = view.getTerminal()
        XCTAssertEqual(terminal.displayTopRow, 0)
        XCTAssertGreaterThanOrEqual(terminal.displayedRows().count, terminal.rows, "padded to a full screen")
    }

    /// A burst with nothing to fold (the usual output) must not rebuild the
    /// folded view on every scrolled line: over a full scrollback that was
    /// quadratic (50 000 lines took 236 s in a debug build).
    func testABurstWithNothingToFoldBuildsTheViewOncePerChunk() {
        final class Counting: TerminalRowFolder {
            var builds = 0
            func rowKind(_ text: String) -> UInt8 { 0 }
            func folds(in kinds: [UInt8]) -> [TerminalRowFold] { builds += 1; return [] }
            func label(hiddenRows: Int, expanded: Bool) -> String { "" }
        }
        let view = terminal()
        let folder = Counting()
        view.getTerminal().rowFolder = folder
        feed(view, lines: (0..<2_000).map { "line \($0)" })
        XCTAssertLessThanOrEqual(folder.builds, 3, "one chunk of 2000 lines built the folded view \(folder.builds) times")
        _ = view.getTerminal().displayedRows()
        let after = folder.builds
        feed(view, lines: edit)
        XCTAssertLessThanOrEqual(folder.builds - after, 3)
    }
}
