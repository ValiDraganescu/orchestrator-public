import Foundation
import XCTest
import OrchestratorShared

final class TextFindTests: XCTestCase {
    private func matcher(_ text: String, caseSensitive: Bool = false, wholeWord: Bool = false, regex: Bool = false) -> TextMatcher {
        guard case .success(let m) = TextMatcher.compile(TextFindQuery(text: text, caseSensitive: caseSensitive, wholeWord: wholeWord, regex: regex)) else {
            XCTFail("\(text) didn't compile")
            fatalError()
        }
        return m
    }

    private func found(_ m: TextMatcher, in text: String) -> [String] {
        m.ranges(in: text).map { (text as NSString).substring(with: $0) }
    }

    func testPlainQueriesIgnoreCaseAndTakeTheTextLiterally() {
        XCTAssertEqual(found(matcher("foo"), in: "Foo foo FOO"), ["Foo", "foo", "FOO"])
        XCTAssertEqual(found(matcher("a.b"), in: "a.b axb"), ["a.b"], "regex syntax is literal unless Regex is on")
        XCTAssertEqual(found(matcher("(x)"), in: "(x) x"), ["(x)"])
    }

    func testMatchCase() {
        XCTAssertEqual(found(matcher("Foo", caseSensitive: true), in: "Foo foo FOO"), ["Foo"])
    }

    func testWordsMayNotTouchLettersDigitsOrUnderscores() {
        XCTAssertEqual(found(matcher("id", wholeWord: true), in: "id ids _id id_ (id) 2id id."), ["id", "id", "id"])
        XCTAssertEqual(found(matcher("café", wholeWord: true), in: "café cafés"), ["café"])
    }

    func testRegexAnchorsAtLineEndsAndSkipsEmptyMatches() {
        XCTAssertEqual(found(matcher("^b\\w*", regex: true), in: "abc\nbcd\nbee"), ["bcd", "bee"])
        XCTAssertEqual(found(matcher("x*", regex: true), in: "axxbx"), ["xx", "x"], "empty matches between letters are skipped")
        XCTAssertEqual(found(matcher("a.c", regex: true), in: "a\nc abc"), ["abc"], ". stops at a line break")
    }

    func testEmptyAndInvalidQueries() {
        XCTAssertEqual(TextMatcher.compile(TextFindQuery(text: "")).failure, .empty)
        XCTAssertEqual(TextMatcher.compile(TextFindQuery(text: "(", regex: true)).failure, .invalidPattern)
        XCTAssertNotNil(TextMatcher.compile(TextFindQuery(text: "(")).success, "a plain ( is fine")
    }

    func testCountingStopsAtTheLimit() {
        let text = String(repeating: "a ", count: 20)
        XCTAssertEqual(matcher("a").ranges(in: text as NSString, limit: 5).count, 5)
    }

    func testRegexReplacementTemplates() {
        let m = matcher("(\\w+)@(\\w+)", regex: true)
        let text = "me@host" as NSString
        let range = m.ranges(in: text)[0]
        XCTAssertEqual(m.replacement(forMatchAt: range, in: text, with: "$2 at $1"), "host at me")
        XCTAssertEqual(m.replacement(forMatchAt: range, in: text, with: "$1\\n$2\\t!"), "me\nhost\t!")
        XCTAssertEqual(m.replacement(forMatchAt: range, in: text, with: "\\$1 \\\\"), "$1 \\")
    }

    func testPlainReplacementIsTakenAsIs() {
        let m = matcher("x")
        let text = "x" as NSString
        XCTAssertEqual(m.replacement(forMatchAt: NSRange(location: 0, length: 1), in: text, with: "$0 \\n"), "$0 \\n")
    }

    func testWordReplacementKeepsItsContext() {
        // The lookbehind sees the character before the match.
        let m = matcher("id", wholeWord: true, regex: true)
        let text = "x id" as NSString
        XCTAssertEqual(m.replacement(forMatchAt: NSRange(location: 2, length: 2), in: text, with: "[$0]"), "[id]")
    }

    func testReplaceAll() {
        let (text, count) = matcher("cat").replacingAll(in: "Cat cat concat", with: "dog")
        XCTAssertEqual(text, "dog dog condog")
        XCTAssertEqual(count, 3)
        let (swapped, n) = matcher("(\\d+)-(\\d+)", regex: true).replacingAll(in: "1-2, 30-40", with: "$2-$1")
        XCTAssertEqual(swapped, "2-1, 40-30")
        XCTAssertEqual(n, 2)
        XCTAssertEqual(matcher("zzz").replacingAll(in: "abc", with: "x").count, 0)
    }

    func testUTF16Ranges() {
        let text = "😀 naïve 😀 naïve"
        let ranges = matcher("naïve").ranges(in: text)
        XCTAssertEqual(ranges.map(\.location), [3, 12], "emoji are two UTF-16 units")
    }

    func testFirstIndexAtOrAfter() {
        let ranges = [NSRange(location: 2, length: 1), NSRange(location: 5, length: 1), NSRange(location: 9, length: 1)]
        XCTAssertEqual(NSRange.firstIndex(in: ranges, atOrAfter: 0), 0)
        XCTAssertEqual(NSRange.firstIndex(in: ranges, atOrAfter: 5), 1)
        XCTAssertEqual(NSRange.firstIndex(in: ranges, atOrAfter: 6), 2)
        XCTAssertEqual(NSRange.firstIndex(in: ranges, atOrAfter: 10), 3)
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }

    var success: Success? {
        if case .success(let value) = self { return value }
        return nil
    }
}
