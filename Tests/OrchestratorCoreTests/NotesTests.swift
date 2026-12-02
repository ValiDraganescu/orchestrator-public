import XCTest
@testable import OrchestratorCore

final class NoteVoiceCommandsTests: XCTestCase {
    private typealias P = NoteVoiceCommands.Part

    func testWholeUtteranceCommands() {
        XCTAssertEqual(NoteVoiceCommands.parse("Screenshot 1."), [.screenshot(monitor: 1)])
        XCTAssertEqual(NoteVoiceCommands.parse("Screenshot two"), [.screenshot(monitor: 2)])
        XCTAssertEqual(NoteVoiceCommands.parse("screen shot 2"), [.screenshot(monitor: 2)])
        XCTAssertEqual(NoteVoiceCommands.parse("Screen-shot one."), [.screenshot(monitor: 1)])
        XCTAssertEqual(NoteVoiceCommands.parse("Take a screenshot of monitor two."), [.screenshot(monitor: 2)])
        XCTAssertEqual(NoteVoiceCommands.parse("Screenshot on screen 1"), [.screenshot(monitor: 1)])
        XCTAssertEqual(NoteVoiceCommands.parse("Screenshots two."), [.screenshot(monitor: 2)])
    }

    func testHomophonesAtTheEnd() {
        XCTAssertEqual(NoteVoiceCommands.parse("Screenshot to."), [.screenshot(monitor: 2)])
        XCTAssertEqual(NoteVoiceCommands.parse("Screenshot too"), [.screenshot(monitor: 2)])
        XCTAssertEqual(NoteVoiceCommands.parse("Screenshot won."), [.screenshot(monitor: 1)])
        XCTAssertEqual(NoteVoiceCommands.parse("This is the bug, screenshot to."),
                       [.text("This is the bug"), .screenshot(monitor: 2)])
    }

    func testHomophonesMidSentenceStayProse() {
        XCTAssertEqual(NoteVoiceCommands.parse("I took a screenshot to show the team."),
                       [.text("I took a screenshot to show the team.")])
        XCTAssertEqual(NoteVoiceCommands.parse("We need a screenshot for the report."),
                       [.text("We need a screenshot for the report.")])
    }

    func testHomophoneAfterTargetWordCounts() {
        XCTAssertEqual(NoteVoiceCommands.parse("screenshot monitor to and then the logs"),
                       [.screenshot(monitor: 2), .text("And then the logs")])
    }

    func testCommandInsideProseSplitsIt() {
        XCTAssertEqual(
            NoteVoiceCommands.parse("Here's the broken layout, screenshot two, and the console shows the error."),
            [.text("Here's the broken layout"), .screenshot(monitor: 2), .text("And the console shows the error.")]
        )
        XCTAssertEqual(
            NoteVoiceCommands.parse("Dashboard first. Take a screenshot 1. Then the settings page, screenshot 2."),
            [.text("Dashboard first."), .screenshot(monitor: 1), .text("Then the settings page"), .screenshot(monitor: 2)]
        )
    }

    func testBareScreenshotOnlyAsWholeUtterance() {
        XCTAssertEqual(NoteVoiceCommands.parse("Screenshot."), [.screenshot(monitor: nil)])
        XCTAssertEqual(NoteVoiceCommands.parse("Take a screenshot please."), [.screenshot(monitor: nil)])
        XCTAssertEqual(NoteVoiceCommands.parse("Remember to take a screenshot of the error."),
                       [.text("Remember to take a screenshot of the error.")])
    }

    func testOutOfRangeNumbersAreProse() {
        XCTAssertEqual(NoteVoiceCommands.parse("The screenshot 2024 report."),
                       [.text("The screenshot 2024 report.")])
    }

    func testParagraphBreak() {
        XCTAssertEqual(NoteVoiceCommands.parse("New paragraph."), [.paragraphBreak])
        XCTAssertEqual(NoteVoiceCommands.parse("That's it. Next paragraph. Moving on."),
                       [.text("That's it."), .paragraphBreak, .text("Moving on.")])
    }

    func testLiveTranscriptCommandsAreLoose() {
        func live(_ text: String) -> [Int] { NoteVoiceCommands.screenshotCommands(inPartial: text).map(\.monitor) }
        XCTAssertEqual(live("here is the bug screenshot two"), [2])
        XCTAssertEqual(live("screenshot 1 and screenshot 2"), [1, 2])
        // Streaming mishearings seen in the log (the final pass had "screenshot one/two").
        XCTAssertEqual(live("in the shot one the comment it's not very realistic"), [1])
        XCTAssertEqual(live("screenshot though"), [2])
        XCTAssertEqual(live("example screenshot too"), [2])
        XCTAssertEqual(live("take a screot two"), [2])
        // A homophone counts at the end; "to show…" is prose (the capture
        // already taken stays until the final transcript decides).
        XCTAssertEqual(live("screenshot to"), [2])
        XCTAssertEqual(live("a screenshot to show you"), [])
        // No number yet; "screen" alone is prose.
        XCTAssertEqual(live("screenshot"), [])
        XCTAssertEqual(live("on screen two the button"), [])
        // The word index is the capture's identity across partials.
        XCTAssertEqual(NoteVoiceCommands.screenshotCommands(inPartial: "look screenshot one").map(\.word), [2])
    }

    func testPlainProseUntouched() {
        XCTAssertEqual(NoteVoiceCommands.parse("The cache is never invalidated."),
                       [.text("The cache is never invalidated.")])
        XCTAssertEqual(NoteVoiceCommands.parse(""), [])
    }
}

final class NoteDocumentTests: XCTestCase {
    func testRoundTrip() {
        var doc = NoteDocument(title: "Note — Thu 2 Oct 2026, 14:32")
        doc.appendText("First thought.", newParagraph: true)
        doc.appendText("Still the same thought.", newParagraph: false)
        doc.appendImage(file: "screenshot-2-143205.png", caption: "Monitor 2 · DELL · 14:32:05")
        doc.appendText("After the picture.", newParagraph: false)
        let md = doc.markdown(folder: "/tmp/notes/2026-10-02-143200")
        XCTAssertTrue(md.contains("![Monitor 2 · DELL · 14:32:05](screenshot-2-143205.png)\n`/tmp/notes/2026-10-02-143200/screenshot-2-143205.png`"))
        XCTAssertEqual(NoteDocument.parse(md), NoteDocument(title: "Note — Thu 2 Oct 2026, 14:32", blocks: [
            .text("First thought. Still the same thought."),
            .image(file: "screenshot-2-143205.png", caption: "Monitor 2 · DELL · 14:32:05"),
            .text("After the picture."),
        ]))
    }

    func testPathEchoSurvivesAMovedFolder() {
        let md = "# T\n\n![c](a.png)\n`/old/place/a.png`\n\nText\n"
        XCTAssertEqual(NoteDocument.parse(md).blocks, [.image(file: "a.png", caption: "c"), .text("Text")])
    }

    func testHandEditedMarkdownKeepsLines() {
        let md = "# Groceries\n\n- milk\n- eggs\n\nOther stuff\n"
        XCTAssertEqual(NoteDocument.parse(md).blocks, [.text("- milk\n- eggs"), .text("Other stuff")])
    }

    func testPortableMarkdownPointsImagesAtTheirFiles() {
        let folder = "/Users/me/Library/Application Support/Orchestrator/notes/2026-10-02-113800"
        let md = "# T\n\nText ![inline](shot%20one.png) here.\n\n![Monitor 2 · DELL](screenshot-2-113840.png)\n`\(folder)/screenshot-2-113840.png`\n\n![abs](/tmp/a.png) ![web](https://x.com/b.png)\n"
        XCTAssertEqual(NoteDocument.portableMarkdown(md, folder: folder), "# T\n\nText ![inline](<\(folder)/shot one.png>) here.\n\n![Monitor 2 · DELL](<\(folder)/screenshot-2-113840.png>)\n`\(folder)/screenshot-2-113840.png`\n\n![abs](/tmp/a.png) ![web](https://x.com/b.png)\n")
    }

    func testNoHeadingMeansNoTitle() {
        XCTAssertEqual(NoteDocument.parse("just text\n"), NoteDocument(title: "", blocks: [.text("just text")]))
    }
}

final class NoteStoreTests: XCTestCase {
    private var root: String!

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("notes-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    func testCreateListLoadSave() throws {
        let store = NoteStore(root: root)
        let early = Date(timeIntervalSince1970: 1_790_000_000)
        let late = early.addingTimeInterval(3600)
        let a = try store.create(at: early)
        let b = try store.create(at: late, title: "Standup")
        XCTAssertEqual(store.list().map(\.id), [b, a])
        XCTAssertEqual(store.list().first?.title, "Standup")

        var doc = try store.load(a)
        doc.appendText("Hello notes.", newParagraph: true)
        try store.save(doc, id: a)
        let summary = try XCTUnwrap(store.summary(for: a))
        XCTAssertEqual(summary.preview, "Hello notes.")
        XCTAssertEqual(summary.createdAt, NoteStore.date(fromFolderName: a))
    }

    func testSameSecondGetsDistinctFolders() throws {
        let store = NoteStore(root: root)
        let now = Date()
        let a = try store.create(at: now)
        let b = try store.create(at: now)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(store.list().count, 2)
    }

    func testScreenshotNamesNeverCollide() throws {
        let store = NoteStore(root: root)
        let now = Date()
        let id = try store.create(at: now)
        let first = store.screenshotFileName(id: id, monitor: 2, at: now)
        XCTAssertTrue(first.hasPrefix("screenshot-2-"))
        FileManager.default.createFile(atPath: (store.folder(for: id) as NSString).appendingPathComponent(first), contents: Data())
        let second = store.screenshotFileName(id: id, monitor: 2, at: now)
        XCTAssertNotEqual(second, first)
        let third = store.screenshotFileName(id: id, monitor: 2, at: now, taken: [second])
        XCTAssertFalse([first, second].contains(third))
        XCTAssertFalse(store.screenshotFileName(id: id, monitor: nil, at: now).contains("--"))
    }
}

final class NoteTitlerTests: XCTestCase {
    private let doc = NoteDocument(title: "Note — Thu 2 Oct 2026, 11:38", blocks: [
        .text("The login page is broken on mobile."),
        .image(file: "screenshot-2-113840.png", caption: "Monitor 2 · Built-in Retina Display · 11:38:40"),
        .text("The console shows a null pointer error."),
    ])

    func testInputIsTextOnlyWithPicturesAsMarkers() throws {
        let input = try XCTUnwrap(NoteTitler.input(for: doc))
        XCTAssertEqual(input, "The login page is broken on mobile.\n\n[screenshot]\n\nThe console shows a null pointer error.")
        XCTAssertFalse(input.contains(".png"))
        XCTAssertFalse(input.contains("Monitor 2"))
    }

    func testNoProseMeansNothingToTitle() {
        XCTAssertNil(NoteTitler.input(for: NoteDocument(title: "", blocks: [.image(file: "a.png", caption: "c")])))
        XCTAssertNil(NoteTitler.input(for: NoteDocument(title: "")))
    }

    func testRunHasNoToolsAndUsesHaiku() {
        let args = NoteTitler.arguments
        XCTAssertEqual(args[args.firstIndex(of: "--model")! + 1], "haiku")
        XCTAssertEqual(args[args.firstIndex(of: "--tools")! + 1], "")
        XCTAssertFalse(args.contains("--bare"), "--bare blocks the keychain OAuth login")
    }

    func testParseTitle() {
        XCTAssertEqual(NoteTitler.parseTitle("Mobile login submit button unreachable\n"), "Mobile login submit button unreachable")
        XCTAssertEqual(NoteTitler.parseTitle("Title: \"Session handler crash.\""), "Session handler crash")
        XCTAssertEqual(NoteTitler.parseTitle("**Login bug notes**"), "Login bug notes")
        XCTAssertEqual(NoteTitler.parseTitle("\n\n# Crash triage\nextra chatter"), "Crash triage")
        XCTAssertNil(NoteTitler.parseTitle("none"))
        XCTAssertNil(NoteTitler.parseTitle("  \n"))
        let long = String(repeating: "word ", count: 40)
        XCTAssertLessThanOrEqual(NoteTitler.parseTitle(long)!.count, 80)
    }

    func testReplacingTitleKeepsTheRestByteForByte() {
        let md = "# Note — Thu 2 Oct 2026, 11:38\n\n- milk\n-   eggs\n\n\n![c](a.png)\n`/x/a.png`\n"
        XCTAssertEqual(NoteDocument.replacingTitle(in: md, with: "Groceries"),
                       "# Groceries\n\n- milk\n-   eggs\n\n\n![c](a.png)\n`/x/a.png`\n")
        XCTAssertEqual(NoteDocument.replacingTitle(in: "just text\n", with: "T"), "# T\n\njust text\n")
    }

    func testDefaultTitleDetection() {
        XCTAssertTrue(NoteStore.isDefaultTitle(NoteStore.defaultTitle(for: Date())))
        XCTAssertTrue(NoteStore.isDefaultTitle(""))
        XCTAssertFalse(NoteStore.isDefaultTitle("Mobile login bug"))
    }

    /// Real `claude -p --model haiku`. Opt in: `NOTE_TITLER_LIVE=1 swift test --filter NoteTitlerTests`.
    func testLiveHaikuTitle() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["NOTE_TITLER_LIVE"] == "1", "set NOTE_TITLER_LIVE=1")
        let title = try await XCTUnwrapAsync(await NoteTitler.generate(for: doc))
        print("live title: \(title)")
        XCTAssertFalse(title.isEmpty)
        XCTAssertLessThanOrEqual(title.count, 80)
        XCTAssertFalse(title.contains("\n"))
    }

    private func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
        try XCTUnwrap(value, file: file, line: line)
    }
}
