import AppKit
import SwiftUI
import XCTest
import OrchestratorShared
@testable import OrchestratorSyntax

/// The editor's find engine in a real `CodeEditor`: where typing lands,
/// stepping and wrapping, the counter, re-finding as the text changes,
/// Replace and Replace All as undoable edits, and closing.
@MainActor
final class TextViewFinderTests: XCTestCase {
    @MainActor
    private final class Host {
        let session = FindSession()
        let view: NSHostingView<CodeEditor>
        let window: NSWindow
        var text: String

        init(_ text: String) {
            self.text = text
            view = NSHostingView(rootView: CodeEditor(text: .constant(text), language: nil, documentVersion: 1, fontSize: 13))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = view
            let session = session
            view.rootView = CodeEditor(text: Binding(get: { [unowned self] in self.text }, set: { [unowned self] in self.text = $0 }),
                                       language: nil, documentVersion: 1, fontSize: 13, find: session)
            view.layoutSubtreeIfNeeded()
        }

        var textView: CodeTextView { Self.find(in: view)! }
        var finder: TextViewFinder { textView.finder! }

        private static func find(in view: NSView) -> CodeTextView? {
            if let hit = view as? CodeTextView { return hit }
            for sub in view.subviews { if let hit = find(in: sub) { return hit } }
            return nil
        }

        var selected: String { (textView.string as NSString).substring(with: textView.selectedRange()) }
    }

    private func settle(_ seconds: Double) {
        autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    }

    /// Runs the main loop until `done`, 10 s at most. The search runs off
    /// main and publishes a tick later: a fixed wait (it was 0.3 s) is too
    /// long on an idle machine and too short on a busy one. It asserts
    /// nothing: the checks after it fail if the state never came.
    private func settle(until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !done(), Date() < deadline { settle(0.01) }
    }

    /// Until the search has found `count` matches and the session says so.
    private func settle(_ host: Host, found count: Int) {
        settle {
            guard host.finder.matches.count == count, case .matches(_, let total, _) = host.session.status else { return false }
            return total == count
        }
    }

    private func settle(_ host: Host, status: FindSession.Status) {
        settle { host.session.status == status }
    }

    private func query(_ text: String, regex: Bool = false, wholeWord: Bool = false) -> TextFindQuery {
        TextFindQuery(text: text, wholeWord: wholeWord, regex: regex)
    }

    func testTypingLandsOnTheFirstMatchAfterTheCaret() {
        let host = Host("one foo\ntwo foo\nthree foo\n")
        host.textView.setSelectedRange(NSRange(location: 9, length: 0))
        host.session.open(.text)
        host.session.setQuery(query("foo"))
        settle(host, found: 3)
        XCTAssertEqual(host.finder.matches.count, 3)
        XCTAssertEqual(host.textView.selectedRange(), NSRange(location: 12, length: 3), "the match after the caret, not the first in the file")
        XCTAssertEqual(host.session.status, .matches(index: 2, total: 3, capped: false))
    }

    func testSteppingWrapsBothWays() {
        let host = Host("a x b x c x")
        host.session.open(.text)
        host.session.setQuery(query("x"))
        settle(host, found: 3)
        XCTAssertEqual(host.textView.selectedRange().location, 2)
        host.session.next()
        host.session.next()
        XCTAssertEqual(host.textView.selectedRange().location, 10)
        host.session.next()
        XCTAssertEqual(host.textView.selectedRange().location, 2, "past the last match wraps to the first")
        host.session.previous()
        XCTAssertEqual(host.textView.selectedRange().location, 10, "before the first wraps to the last")
        // The session publishes its status a tick after the step. A fixed 50ms was not always
        // enough for that tick on a busy main run loop (the status still read the step before).
        let wrapped = FindSession.Status.matches(index: 3, total: 3, capped: false)
        let deadline = Date().addingTimeInterval(3)
        while host.session.status != wrapped, Date() < deadline { settle(0.02) }
        XCTAssertEqual(host.session.status, wrapped)
    }

    func testNoMatchesAndBadPatterns() {
        let host = Host("abc")
        host.session.open(.text)
        host.session.setQuery(query("zzz"))
        settle(host, status: .matches(index: 0, total: 0, capped: false))
        XCTAssertEqual(host.session.status, .matches(index: 0, total: 0, capped: false))
        host.session.setQuery(query("(", regex: true))
        settle(host, status: .invalidPattern)
        XCTAssertEqual(host.session.status, .invalidPattern)
        XCTAssertTrue(host.finder.matches.isEmpty)
    }

    func testEditingTheTextFindsAgainWithoutMovingTheCaret() {
        let host = Host("foo bar")
        host.session.open(.text)
        host.session.setQuery(query("foo"))
        settle(host, found: 1)
        XCTAssertEqual(host.finder.matches.count, 1)
        host.textView.setSelectedRange(NSRange(location: 7, length: 0))
        host.textView.insertText(" foo", replacementRange: host.textView.selectedRange())
        settle(host, found: 2)
        XCTAssertEqual(host.finder.matches.count, 2)
        XCTAssertEqual(host.textView.selectedRange(), NSRange(location: 11, length: 0), "the caret stays where typing left it")
    }

    func testReplaceSwapsTheCurrentMatchAndSelectsTheNext() {
        let host = Host("cat cat cat")
        host.session.open(.text, replace: true)
        host.session.setQuery(query("cat"))
        settle(host, found: 3)
        host.session.replacement = "dog"
        host.session.replaceCurrent()
        XCTAssertEqual(host.textView.string, "dog cat cat")
        XCTAssertEqual(host.text, "dog cat cat", "the edit flows out like typing")
        XCTAssertEqual(host.textView.selectedRange(), NSRange(location: 4, length: 3))
        host.textView.undoManager?.undo()
        XCTAssertEqual(host.textView.string, "cat cat cat", "one undo step")
    }

    func testRegexReplaceAllIsOneUndoStep() {
        let host = Host("a=1\nb=2\nc=3\n")
        host.session.open(.text, replace: true)
        host.session.setQuery(query("(\\w)=(\\d)", regex: true))
        settle(host, found: 3)
        host.session.replacement = "$2:$1"
        host.session.replaceAll()
        XCTAssertEqual(host.textView.string, "1:a\n2:b\n3:c\n")
        settle(host, status: .matches(index: 0, total: 0, capped: false))
        XCTAssertEqual(host.session.status, .matches(index: 0, total: 0, capped: false))
        host.textView.undoManager?.undo()
        XCTAssertEqual(host.textView.string, "a=1\nb=2\nc=3\n")
    }

    func testOpeningSeedsTheQueryWithAOneLineSelection() {
        let host = Host("let value = value + 1")
        host.textView.setSelectedRange(NSRange(location: 4, length: 5))
        host.session.open(.text)
        XCTAssertEqual(host.session.query.text, "value")
        settle(host, found: 2)
        XCTAssertEqual(host.finder.matches.count, 2)
        XCTAssertEqual(host.textView.selectedRange(), NSRange(location: 4, length: 5), "starts on the selected occurrence")

        host.session.close()
        host.textView.setSelectedRange(NSRange(location: 0, length: 9))
        host.textView.setSelectedRange(NSRange(location: 3, length: 0))
        host.session.open(.text)
        XCTAssertEqual(host.session.query.text, "value", "no selection: the last query stays")
    }

    func testClosingDropsTheHighlightsAndKeepsTheMatchSelected() {
        let host = Host("x y x")
        host.session.open(.text)
        host.session.setQuery(query("x"))
        settle(host, found: 2)
        host.session.close()
        XCTAssertFalse(host.session.isOpen)
        XCTAssertTrue(host.finder.matches.isEmpty)
        XCTAssertTrue(host.finder.rects(in: host.textView.bounds).isEmpty)
        XCTAssertEqual(host.selected, "x")
    }

    func testHighlightRectsCoverTheVisibleMatches() {
        let host = Host((1...200).map { "line \($0) needle" }.joined(separator: "\n"))
        host.session.open(.text)
        host.session.setQuery(query("needle"))
        settle(host, found: 200)
        XCTAssertEqual(host.finder.matches.count, 200)
        let visible = host.textView.visibleRect
        let rects = host.finder.rects(in: visible)
        XCTAssertFalse(rects.isEmpty)
        XCTAssertLessThan(rects.count, 200, "only what's on screen is drawn")
        XCTAssertEqual(rects.filter(\.current).count, 1)
    }

    func testCmdGWithTheBarClosedStepsWithTheLastQuery() {
        let host = Host("q a q b q")
        host.session.open(.text)
        host.session.setQuery(query("q"))
        settle(host, found: 3)
        host.session.close()
        host.textView.setSelectedRange(NSRange(location: 3, length: 0))
        host.session.step(forward: true, in: .text)
        settle(host, found: 3)
        host.session.step(forward: true, in: .text)
        XCTAssertTrue(host.session.isOpen)
        XCTAssertEqual(host.selected, "q")
    }
}
