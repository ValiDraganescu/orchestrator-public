import XCTest
@testable import OrchestratorSecurity

final class ToolRunnerTests: XCTestCase {
    /// Deltas for several checkouts run their `git show`s at once; runs that
    /// share a label (and a millisecond) must never read each other's
    /// stdout, or a lockfile goes missing from a delta's base and every
    /// package in it reads as brought in.
    func testConcurrentRunsWithTheSameLabelEachReadTheirOwnOutput() async throws {
        let dir = InventoryFixtures.temporaryDirectory(self)
        let runner = ToolRunner(logDirectory: dir)
        let outputs = try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for i in 0..<40 {
                group.addTask { (i, try await runner.run("/bin/sh", ["-c", "printf \(i)"], label: "git-show", timeout: 30).text) }
            }
            return try await group.reduce(into: [Int: String]()) { $0[$1.0] = $1.1 }
        }
        for i in 0..<40 { XCTAssertEqual(outputs[i], "\(i)") }
        let left = try FileManager.default.contentsOfDirectory(atPath: dir)
        XCTAssertTrue(left.isEmpty, "a successful run leaves no files: \(left.prefix(3))")
    }

    func testAFailedRunKeepsItsLogUnderAReadableName() async throws {
        let dir = InventoryFixtures.temporaryDirectory(self)
        let runner = ToolRunner(logDirectory: dir)
        let out = try await runner.run("/bin/sh", ["-c", "echo nope >&2; exit 3"], label: "git-show", timeout: 30)
        XCTAssertFalse(out.ok)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir)
        XCTAssertEqual(left.count, 1)
        XCTAssertTrue(left[0].hasPrefix("git-show-"), left[0])
    }
}
