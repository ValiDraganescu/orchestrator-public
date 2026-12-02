import XCTest
@testable import OrchestratorPullRequests

final class ReviewInstructionsTests: XCTestCase {
    private var dir: URL!
    private var instructions: ReviewInstructions!
    private let project = UUID()

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("review-instructions-\(UUID().uuidString)")
        instructions = ReviewInstructions(directory: dir)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    func testTheDefaultIsWrittenOnFirstReadAndAnEditWins() throws {
        XCTAssertEqual(instructions.shared(), ReviewInstructions.defaultText)
        XCTAssertTrue(FileManager.default.fileExists(atPath: instructions.sharedURL.path), "written where the operator edits it")
        try "my rules".write(to: instructions.sharedURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(instructions.shared(), "my rules", "read fresh, no cache")
        XCTAssertEqual(try instructions.resetShared(), ReviewInstructions.defaultText)
        XCTAssertEqual(instructions.shared(), ReviewInstructions.defaultText)
    }

    func testTheProjectsExtraEndsTheCombinedText() throws {
        try instructions.setShared("Shared rules.\n")
        XCTAssertEqual(instructions.combined(projectID: project, projectName: "Shop"), "Shared rules.", "no extra, no section")

        try instructions.setProjectExtra(project, "Read STANDARDS.md.\n")
        let combined = instructions.combined(projectID: project, projectName: "Shop")
        XCTAssertTrue(combined.hasPrefix("Shared rules.\n\n## This project (Shop)\n"))
        XCTAssertTrue(combined.hasSuffix("Read STANDARDS.md."))
        XCTAssertEqual(instructions.combined(projectID: UUID(), projectName: nil), "Shared rules.", "another project doesn't get it")

        try instructions.setProjectExtra(project, "  \n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: instructions.projectURL(project).path), "blank removes the file")
    }

    private func backups(_ url: URL) -> [String] {
        instructions.backups(of: url).reversed().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "?" }
    }

    /// A clock that moves on by `step` every time it is read.
    private func clock(from start: Date = Date(), step: TimeInterval) {
        nonisolated(unsafe) var t = start
        instructions.now = { t = t.addingTimeInterval(step); return t }
    }

    func testEveryVersionThatSettlesIsKeptAndKeystrokesAreNot() throws {
        clock(step: 1)
        try instructions.setShared("v1")
        XCTAssertEqual(instructions.shared(), "v1")
        XCTAssertEqual(backups(instructions.sharedURL), ["v1"], "a read keeps what it found")
        _ = instructions.shared()
        XCTAssertEqual(backups(instructions.sharedURL), ["v1"], "once")

        try instructions.setShared("v1 a")
        try instructions.setShared("v1 ab")
        try instructions.setShared("v1 abc")
        XCTAssertEqual(backups(instructions.sharedURL), ["v1"], "typing: the text it replaces is a keystroke old")
        instructions.snapshot()
        XCTAssertEqual(backups(instructions.sharedURL), ["v1", "v1 abc"], "the pause keeps where typing stopped")

        try "edited directly".write(to: instructions.sharedURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(instructions.shared(), "edited directly")
        XCTAssertEqual(backups(instructions.sharedURL), ["v1", "v1 abc", "edited directly"], "an outside edit is kept on the next read")
    }

    func testASettledVersionIsKeptBeforeAWriteReplacesIt() throws {
        try instructions.setShared("old")
        clock(from: Date().addingTimeInterval(ReviewInstructions.settleTime + 5), step: 1)
        try instructions.resetShared()
        XCTAssertEqual(backups(instructions.sharedURL), ["old"])
    }

    func testClearingAProjectKeepsItsLastText() throws {
        clock(step: 1)
        try instructions.setProjectExtra(project, "project rules")
        try instructions.setProjectExtra(project, "")
        XCTAssertEqual(backups(instructions.projectURL(project)), ["project rules"])
        XCTAssertEqual(backups(instructions.sharedURL), [], "per file")
    }
}
