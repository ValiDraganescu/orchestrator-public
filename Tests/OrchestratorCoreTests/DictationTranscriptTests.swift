import XCTest
import OrchestratorShared
@testable import OrchestratorCore

/// Dictation with spoken screenshots: what the parser takes from a
/// dictated utterance, and how prose and screenshot paths compose into the
/// delivered text.
final class DictationTranscriptTests: XCTestCase {
    override func setUp() {
        super.setUp()
        TestNamespaceIsolation.activate()
    }

    // MARK: - Parsing a dictated utterance

    func testDictationKeepsParagraphWordsAsProse() {
        XCTAssertEqual(NoteVoiceCommands.parse("Start a new paragraph here", paragraphs: false),
                       [.text("Start a new paragraph here")])
        XCTAssertEqual(NoteVoiceCommands.parse("Start a new paragraph here"),
                       [.text("Start a"), .paragraphBreak, .text("Here")])
    }

    func testDictationStillTakesScreenshots() {
        XCTAssertEqual(NoteVoiceCommands.parse("Look at this, screenshot two, the console shows the error", paragraphs: false),
                       [.text("Look at this"), .screenshot(monitor: 2), .text("The console shows the error")])
    }

    // MARK: - Composing

    private let path1 = "/Users/me/Pictures/Orchestrator/Dictation/screenshot-2026-10-02-170512-monitor-1.png"
    private let path2 = "/Users/me/Pictures/Orchestrator/Dictation/screenshot-2026-10-02-170514-monitor-2.png"

    func testScreenshotsBecomePathsWhereTheyWereSaid() async {
        var t = DictationTranscript()
        t.append(prose: "Look at this")
        t.append(screenshot: path2, label: "Monitor 2")
        t.append(prose: "The console shows the error")
        let out = await t.composed { $0 }
        XCTAssertEqual(out, "Look at this \(path2) The console shows the error")
        XCTAssertEqual(t.screenshotCount, 1)
        XCTAssertEqual(t.preview, "Look at this [Monitor 2 screenshot] The console shows the error")
    }

    func testOnlyProseIsCleanedOneRunAtATime() async {
        var t = DictationTranscript()
        t.append(prose: "um so")
        t.append(prose: "this one")
        t.append(screenshot: path1, label: "Monitor 1")
        t.append(screenshot: path2, label: "Monitor 2")
        t.append(prose: "and uh that")
        var runs: [String] = []
        let out = await t.composed { run in
            runs.append(run)
            return run.replacingOccurrences(of: "um ", with: "").replacingOccurrences(of: "uh ", with: "")
        }
        XCTAssertEqual(runs, ["um so this one", "and uh that"], "consecutive prose is one run; paths never reach the cleaner")
        XCTAssertEqual(out, "so this one \(path1) \(path2) and that")
    }

    func testScreenshotAloneAndEmptyProse() async {
        var t = DictationTranscript()
        t.append(prose: "   ")
        XCTAssertTrue(t.isEmpty)
        t.append(screenshot: path1, label: "Monitor 1")
        let out = await t.composed { _ in "" }
        XCTAssertEqual(out, path1)
    }

    // MARK: - Files

    func testScreenshotFileNames() {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 10; parts.day = 2; parts.hour = 17; parts.minute = 5; parts.second = 12
        let date = Calendar.current.date(from: parts)!
        XCTAssertEqual(DictationTranscript.screenshotFileName(monitor: 2, at: date) { _ in false },
                       "screenshot-2026-10-02-170512-monitor-2.png")
        XCTAssertEqual(DictationTranscript.screenshotFileName(monitor: nil, at: date) { _ in false },
                       "screenshot-2026-10-02-170512.png")
        let taken: Set = ["screenshot-2026-10-02-170512-monitor-2.png", "screenshot-2026-10-02-170512-monitor-2-2.png"]
        XCTAssertEqual(DictationTranscript.screenshotFileName(monitor: 2, at: date) { taken.contains($0) },
                       "screenshot-2026-10-02-170512-monitor-2-3.png")
    }

    func testScreenshotFolderIsUnderPictures() {
        let folder = DictationTranscript.screenshotFolder()
        XCTAssertTrue(folder.hasSuffix("/Pictures/\(AppSupportNamespace.name)/Dictation"), folder)
        XCTAssertFalse(folder.contains(" "), "the path travels as plain text — no spaces")
    }
}
