import AppKit
import XCTest
@testable import OrchestratorCore
import SwiftTerm

final class TerminalFindTests: XCTestCase {
    private func terminal(_ lines: [String]) -> TerminalHostView {
        let view = TerminalHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
        view.getTerminal().changeScrollback(50_000)
        let text = lines.joined(separator: "\r\n") + "\r\n"
        view.dataReceived(slice: Array(text.utf8)[...])
        return view
    }

    /// Runs `action` and waits for the bar's counter to settle.
    @discardableResult
    private func settle(_ view: TerminalHostView, _ action: () -> Void) -> String {
        let done = expectation(description: "settled")
        done.assertForOverFulfill = false
        view.findSettled = { done.fulfill() }
        action()
        wait(for: [done], timeout: 5)
        view.findSettled = nil
        return view.findBar?.counterText ?? ""
    }

    @discardableResult
    private func type(_ view: TerminalHostView, _ query: String) -> String {
        view.showFindBar()
        return settle(view) {
            view.findBar!.query = query
            view.findBar!.onQueryChange?(query)
        }
    }

    func testLandsOnTheNewestMatchAndStepsOlderAndNewer() {
        let view = terminal((1...30).map { $0 % 10 == 0 ? "needle \($0)" : "hay \($0)" })
        XCTAssertEqual(type(view, "needle"), "3/3", "the bottom match first")
        XCTAssertEqual(view.getSelection(), "needle")
        XCTAssertEqual(settle(view) { view.findOlder() }, "2/3")
        settle(view) { view.findOlder() }
        XCTAssertEqual(settle(view) { view.findOlder() }, "3/3", "wraps to the newest")
        XCTAssertEqual(settle(view) { view.findNewer() }, "1/3", "wraps to the oldest")
    }

    func testCaseRegexNoMatchesAndClose() {
        let view = terminal(["Error one", "error two", "warning"])
        XCTAssertEqual(type(view, "error"), "2/2")
        XCTAssertEqual(type(view, "err(or"), "No matches", "regex off: a literal")
        XCTAssertNil(view.getSelection().flatMap { $0.isEmpty ? nil : $0 }, "no stale match selected")
        XCTAssertEqual(type(view, "Error"), "2/2")
        XCTAssertEqual(view.getSelection(), "error", "case-insensitive by default")
        settle(view) { view.findOlder() }
        XCTAssertEqual(view.findBar?.counterText, "1/2")
        let controls = view.findBar!.subviews.first { $0 is NSStackView }!
        let caseButton = controls.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Aa" }!
        XCTAssertEqual(settle(view) { caseButton.performClick(nil) }, "1/1", "only \"Error\" now")
        XCTAssertEqual(view.getSelection(), "Error", "stays on the current match")
        view.closeFindBar()
        XCTAssertFalse(view.isFindBarOpen)
        XCTAssertNil(view.getSelection().flatMap { $0.isEmpty ? nil : $0 })
    }

    func testNewOutputRecounts() {
        let view = terminal(["needle"])
        XCTAssertEqual(type(view, "needle"), "1/1")
        let counted = settle(view) {
            view.dataReceived(slice: Array("more needle\r\n".utf8)[...])
        }
        XCTAssertTrue(["1/2", "2 matches"].contains(counted), counted)
    }

    func testSnapshotJoinsWrappedRowsAndMapsPositions() {
        let view = TerminalHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
        let cols = view.getTerminal().cols
        let long = String(repeating: "x", count: cols - 3) + "needle" + " tail"
        view.dataReceived(slice: Array(("first\r\n" + long + "\r\n").utf8)[...])
        let snapshot = TerminalTextSnapshot.capture(view.getTerminal())
        let matches = snapshot.matches(of: "NEEDLE", caseSensitive: false, regex: false, limit: 10) ?? []
        XCTAssertEqual(matches.map(\.row), [1], "found across the wrap, on the row it starts")
        XCTAssertEqual(matches.first?.col, cols - 3)
        XCTAssertNil(snapshot.matches(of: "(", caseSensitive: false, regex: true, limit: 10))
        XCTAssertEqual(TerminalTextSnapshot.index(of: Position(col: 0, row: 5), in: matches), 1)
        XCTAssertEqual(TerminalTextSnapshot.index(of: nil, in: matches), 0)
    }

    func testAFullScrollbackCountsOffMain() {
        let view = terminal((1...50_000).map { "line \($0) some build output text here" + ($0 % 500 == 0 ? " needle" : "") })
        let snapshot = TerminalTextSnapshot.capture(view.getTerminal())
        let matches = snapshot.matches(of: "needle", caseSensitive: false, regex: false, limit: 2000)
        XCTAssertEqual(matches?.count, 100)
        XCTAssertEqual(type(view, "needle"), "100/100")
        XCTAssertEqual(type(view, "no such text anywhere"), "No matches")
    }
}
