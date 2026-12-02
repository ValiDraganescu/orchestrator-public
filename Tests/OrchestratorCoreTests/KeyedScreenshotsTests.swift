import FluidAudio
import XCTest
@testable import OrchestratorCore

/// ⇧⌥<n> screenshots: where a key press lands in the utterance's text.
final class KeyedScreenshotsTests: XCTestCase {
    private func words(_ spec: [(String, Double, Double)]) -> [WordTiming] {
        spec.map { WordTiming(word: $0.0, startTime: $0.1, endTime: $0.2) }
    }

    private func mark(_ id: Int, at seconds: Double) -> KeyedScreenshotMarks.Mark {
        KeyedScreenshotMarks.Mark(id: id, sample: Int(seconds * 16_000))
    }

    func testNoMarksIsJustTheText() {
        XCTAssertEqual(KeyedScreenshotMarks.chunks(text: " Hello there. ", words: [], marks: [], duration: 2),
                       [.text("Hello there.")])
        XCTAssertEqual(KeyedScreenshotMarks.chunks(text: "", words: [], marks: [], duration: 2), [])
    }

    func testPressGoesAfterTheWordBeingSaid() {
        let timed = words([("Look", 0.0, 0.3), ("at", 0.3, 0.4), ("this,", 0.4, 0.8),
                           ("the", 1.6, 1.7), ("console", 1.7, 2.2), ("errors.", 2.2, 2.7)])
        // Pressed late in "this" — after its middle (0.6).
        XCTAssertEqual(
            KeyedScreenshotMarks.chunks(text: "Look at this, the console errors.", words: timed,
                                        marks: [mark(0, at: 0.7)], duration: 3),
            [.text("Look at this"), .keyedScreenshot(id: 0), .text("The console errors.")])
    }

    func testSeveralPressesInOrder() {
        let timed = words([("One", 0, 0.5), ("two", 1, 1.5), ("three", 2, 2.5)])
        XCTAssertEqual(
            KeyedScreenshotMarks.chunks(text: "One two three", words: timed,
                                        marks: [mark(1, at: 1.8), mark(0, at: 0.8)], duration: 3),
            [.text("One"), .keyedScreenshot(id: 0), .text("Two"), .keyedScreenshot(id: 1), .text("Three")])
    }

    func testPressBeforeSpeechAndAfterIt() {
        let timed = words([("Hello", 1, 1.5)])
        XCTAssertEqual(
            KeyedScreenshotMarks.chunks(text: "Hello", words: timed,
                                        marks: [mark(0, at: 0.2), mark(1, at: 4)], duration: 5),
            [.keyedScreenshot(id: 0), .text("Hello"), .keyedScreenshot(id: 1)])
    }

    func testSilentUtteranceKeepsTheShot() {
        XCTAssertEqual(KeyedScreenshotMarks.chunks(text: "", words: [], marks: [mark(3, at: 1)], duration: 2),
                       [.keyedScreenshot(id: 3)])
    }

    func testNoTimingsSpreadsWordsOverTheAudio() {
        // Four words over 4s: middles at 0.5, 1.5, 2.5, 3.5.
        XCTAssertEqual(
            KeyedScreenshotMarks.chunks(text: "a b c d", words: [], marks: [mark(0, at: 2)], duration: 4),
            [.text("a b"), .keyedScreenshot(id: 0), .text("C d")])
    }

    func testMismatchedTimingsUseTheTimedWords() {
        let timed = words([("Hi", 0, 0.4), ("there", 0.5, 0.9)])
        XCTAssertEqual(
            KeyedScreenshotMarks.chunks(text: "Hi there friend", words: timed,
                                        marks: [mark(0, at: 0.45)], duration: 1),
            [.text("Hi"), .keyedScreenshot(id: 0), .text("There")])
    }

    func testMarksTrackTheUtteranceInProgress() {
        var marks = KeyedScreenshotMarks()
        XCTAssertEqual(marks.press(atSample: 40_000), 0)
        marks.trimmed(30_000)
        XCTAssertEqual(marks.press(atSample: 20_000), 1)
        XCTAssertEqual(marks.take(), [.init(id: 0, sample: 10_000), .init(id: 1, sample: 20_000)])
        XCTAssertEqual(marks.take(), [])
        marks.trimmed(5)
        XCTAssertEqual(marks.press(atSample: 0), 2) // ids stay unique for the session
    }
}
