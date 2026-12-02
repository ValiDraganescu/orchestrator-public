import XCTest
@testable import OrchestratorCore

/// Tests for `ClaudeTitleWatcher.latestCustomTitle` — the reverse-engineered
/// reader for Claude Code's `/rename` record. Claude writes
/// `{"type":"custom-title","customTitle":"<name>","sessionId":"<id>"}` lines
/// into the session transcript jsonl; the LAST such line is the current name.
/// These tests pin that contract (verified against Claude Code 2.1.161) so a
/// future format drift fails loudly here rather than silently breaking the
/// sidebar mirror.
final class ClaudeTitleWatcherTests: XCTestCase {

    private func writeTemp(_ contents: String) throws -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("title-watcher-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("transcript.jsonl")
        try contents.write(to: file, atomically: true, encoding: .utf8)
        return file.path
    }

    func testReadsTheLastCustomTitle() throws {
        // Two renames — the second must win.
        let jsonl = """
        {"type":"user","message":{"role":"user","content":"hi"}}
        {"type":"custom-title","customTitle":"first-name","sessionId":"abc"}
        {"type":"assistant","message":{"role":"assistant"}}
        {"type":"custom-title","customTitle":"second-name","sessionId":"abc"}
        {"type":"assistant","message":{"role":"assistant"}}
        """
        let path = try writeTemp(jsonl)
        XCTAssertEqual(ClaudeTitleWatcher.latestCustomTitle(inTranscriptAt: path), "second-name")
    }

    func testNoCustomTitleReturnsNil() throws {
        let jsonl = """
        {"type":"user","message":{"role":"user","content":"hi"}}
        {"type":"assistant","message":{"role":"assistant"}}
        """
        let path = try writeTemp(jsonl)
        XCTAssertNil(ClaudeTitleWatcher.latestCustomTitle(inTranscriptAt: path))
    }

    func testEmptyCustomTitleIsIgnored() throws {
        // A blank title is not a usable name — fall back to the prior one.
        let jsonl = """
        {"type":"custom-title","customTitle":"real-name","sessionId":"abc"}
        {"type":"custom-title","customTitle":"","sessionId":"abc"}
        """
        let path = try writeTemp(jsonl)
        XCTAssertEqual(ClaudeTitleWatcher.latestCustomTitle(inTranscriptAt: path), "real-name")
    }

    func testMissingFileReturnsNil() {
        XCTAssertNil(ClaudeTitleWatcher.latestCustomTitle(inTranscriptAt: "/no/such/transcript.jsonl"))
    }

    func testIgnoresCustomTitleSubstringInOtherLines() throws {
        // A user message that merely mentions "custom-title" must not be
        // mistaken for a rename record (the cheap pre-filter is backed by a
        // real type check).
        let jsonl = """
        {"type":"user","message":{"role":"user","content":"what is a custom-title line?"}}
        {"type":"custom-title","customTitle":"the-name","sessionId":"abc"}
        {"type":"user","message":{"role":"user","content":"more about custom-title"}}
        """
        let path = try writeTemp(jsonl)
        XCTAssertEqual(ClaudeTitleWatcher.latestCustomTitle(inTranscriptAt: path), "the-name")
    }

    /// Regression: arming the watch BEFORE the transcript file exists must
    /// still deliver the title once the file appears. The `SessionStart` hook
    /// races Claude's first transcript write; the original code silently
    /// dropped the watch when the file was missing at arm time, which left
    /// `/rename` unmirrored in any project that lost the race.
    @MainActor
    func testArmsBeforeFileExistsThenDelivers() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("title-watcher-race-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("transcript.jsonl").path

        let watcher = ClaudeTitleWatcher()
        let delivered = DeliveredBox()
        watcher.onTitle = { _, title in delivered.value = title }
        let terminalID = UUID()

        // Arm while the file does NOT yet exist — must not silently drop.
        watcher.watch(terminalID: terminalID, transcriptPath: file)

        // Create the transcript with a rename a moment later, simulating
        // Claude writing its first lines after the hook fired.
        try await Task.sleep(nanoseconds: 200_000_000)
        let jsonl = #"{"type":"custom-title","customTitle":"late-name","sessionId":"x"}"#
        try (jsonl + "\n").write(toFile: file, atomically: true, encoding: .utf8)

        // The retry arms within ~500ms, then the on-arm read delivers.
        try await waitUntil(timeoutNanos: 3_000_000_000) { delivered.value == "late-name" }
        XCTAssertEqual(delivered.value, "late-name")
        watcher.unwatchAll()
    }

    // MARK: - Incremental reads

    private func append(_ text: String, to path: String) throws {
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: path))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    private func size(of path: String) throws -> UInt64 {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.size] as? UInt64)
    }

    func testScanFromOffsetSeesOnlyAppendedBytes() throws {
        let path = try writeTemp(#"{"type":"custom-title","customTitle":"old","sessionId":"a"}"# + "\n")
        let first = try XCTUnwrap(ClaudeTitleWatcher.scan(at: path, from: 0))
        XCTAssertEqual(first, .init(title: "old", offset: try size(of: path)))

        // Appended turn records without a rename: the old title is not re-read.
        try append(#"{"type":"assistant"}"# + "\n", to: path)
        XCTAssertEqual(ClaudeTitleWatcher.scan(at: path, from: first.offset),
                       .init(title: nil, offset: try size(of: path)))

        try append(#"{"type":"custom-title","customTitle":"new","sessionId":"a"}"# + "\n", to: path)
        XCTAssertEqual(ClaudeTitleWatcher.scan(at: path, from: first.offset)?.title, "new")
    }

    func testScanRescansAShrunkFile() throws {
        let path = try writeTemp(#"{"type":"custom-title","customTitle":"after-rewrite","sessionId":"a"}"# + "\n")
        XCTAssertEqual(ClaudeTitleWatcher.scan(at: path, from: 10_000_000)?.title, "after-rewrite")
    }

    func testScanFindsATitleCutByAChunkSeam() throws {
        // Place the rename line across the 1 MiB seam counted from the end.
        let tail = String(repeating: "y", count: (1 << 20) - 30) + "\n"
        let jsonl = String(repeating: #"{"type":"assistant"}"# + "\n", count: 1000)
            + #"{"type":"custom-title","customTitle":"seam-name","sessionId":"a"}"# + "\n" + tail
        let path = try writeTemp(jsonl)
        XCTAssertEqual(ClaudeTitleWatcher.scan(at: path, from: 0)?.title, "seam-name")
    }

    @MainActor
    func testWatcherDeliversARenameAppendedLater() async throws {
        let path = try writeTemp(#"{"type":"custom-title","customTitle":"first","sessionId":"a"}"# + "\n")
        let watcher = ClaudeTitleWatcher()
        let delivered = DeliveredBox()
        watcher.onTitle = { _, title in delivered.value = title }
        watcher.watch(terminalID: UUID(), transcriptPath: path)
        try await waitUntil(timeoutNanos: 3_000_000_000) { delivered.value == "first" }

        try append(#"{"type":"user"}"# + "\n" + #"{"type":"custom-title","customTitle":"second","sessionId":"a"}"# + "\n", to: path)
        try await waitUntil(timeoutNanos: 3_000_000_000) { delivered.value == "second" }
        watcher.unwatchAll()
    }

    /// Mutable reference cell so the `onTitle` callback can publish into the
    /// test without a captured `var` (MainActor-isolated, no concurrency).
    @MainActor private final class DeliveredBox { var value: String? }

    @MainActor
    private func waitUntil(timeoutNanos: UInt64, _ condition: () -> Bool) async throws {
        let step: UInt64 = 50_000_000
        var waited: UInt64 = 0
        while waited < timeoutNanos {
            if condition() { return }
            try await Task.sleep(nanoseconds: step)
            waited += step
        }
        XCTFail("condition not met within timeout")
    }
}
