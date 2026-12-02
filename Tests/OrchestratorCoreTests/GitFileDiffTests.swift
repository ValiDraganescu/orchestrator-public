import Foundation
import XCTest
@testable import OrchestratorCore

/// The file viewer's diff source: one file against the last commit, in a
/// real temporary repository.
final class GitFileDiffTests: XCTestCase {
    private var dir = ""

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gitfilediff-\(UUID().uuidString)").path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        git("init", "-q")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: dir)
        super.tearDown()
    }

    private func git(_ args: String...) {
        _ = Worktrees.runGit(args: ["-c", "user.email=t@t", "-c", "user.name=t"] + args, cwd: dir)
    }

    private func write(_ name: String, _ text: String) -> String {
        let path = (dir as NSString).appendingPathComponent(name)
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    func testAnEditAgainstTheLastCommitStagedAndNot() {
        let path = write("src/a.swift", "one\ntwo\nthree\n")
        git("add", "-A"); git("commit", "-qm", "init")
        _ = write("src/a.swift", "one\n2\nthree\n")
        git("add", "-A")
        _ = write("src/a.swift", "one\n2\nthree\nfour\n")
        guard case .diff(let text) = GitFileDiff.load(path: path) else { return XCTFail("expected a diff") }
        XCTAssertTrue(text.contains("-two"))
        XCTAssertTrue(text.contains("+2"), "the staged edit")
        XCTAssertTrue(text.contains("+four"), "and the unstaged one")
    }

    func testUntrackedUnchangedAndOutsideGit() {
        let tracked = write("a.txt", "a\n")
        git("add", "-A"); git("commit", "-qm", "init")
        XCTAssertEqual(GitFileDiff.load(path: tracked), .unchanged)
        let new = write("new.txt", "x\ny\n")
        XCTAssertEqual(GitFileDiff.load(path: new), .untracked("x\ny\n"))
        let ignored = write("build/out.txt", "z\n")
        _ = write(".gitignore", "build/\n")
        XCTAssertEqual(GitFileDiff.load(path: ignored), .unchanged, "ignored files aren't changes")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("nogit-\(UUID().uuidString).txt").path
        try? "q\n".write(toFile: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: outside) }
        XCTAssertEqual(GitFileDiff.load(path: outside), .notInRepo)
    }

    func testARepositoryWithNoCommitYet() {
        let path = write("first.txt", "hello\n")
        git("add", "-A")
        guard case .diff(let text) = GitFileDiff.load(path: path) else { return XCTFail("expected a diff against the empty tree") }
        XCTAssertTrue(text.contains("+hello"))
    }
}
