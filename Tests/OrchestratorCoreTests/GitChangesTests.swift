import Foundation
import XCTest
@testable import OrchestratorCore

final class GitChangesTests: XCTestCase {
    func testParsesEveryRecordKind() {
        let out = [
            "# branch.oid abc",
            "# branch.head feature/x",
            "# branch.upstream origin/feature/x",
            "# branch.ab +2 -1",
            "1 .M N... 100644 100644 100644 aaa bbb src/a b.ts",
            "1 MM N... 100644 100644 100644 aaa bbb src/both.ts",
            "1 A. N... 000000 100644 100644 000 bbb new.sql",
            "1 .D N... 100644 100644 000000 aaa aaa gone.ts",
            "2 R. N... 100644 100644 100644 aaa bbb R100 docs/new.md", "docs/old.md",
            "u UU N... 100644 100644 100644 100644 a b c conflict.txt",
            "? notes/todo.md",
        ].joined(separator: "\0") + "\0"
        let set = GitChanges.parseStatus(out)
        XCTAssertEqual(set.ahead, 2)
        XCTAssertEqual(set.behind, 1)
        XCTAssertEqual(set.changes, [
            GitChange(group: .unstaged, kind: .modified, path: "src/a b.ts"),
            GitChange(group: .staged, kind: .modified, path: "src/both.ts"),
            GitChange(group: .unstaged, kind: .modified, path: "src/both.ts"),
            GitChange(group: .staged, kind: .added, path: "new.sql"),
            GitChange(group: .unstaged, kind: .deleted, path: "gone.ts"),
            GitChange(group: .staged, kind: .renamed, path: "docs/new.md", origPath: "docs/old.md"),
            GitChange(group: .conflicts, kind: .conflicted, path: "conflict.txt"),
            GitChange(group: .untracked, kind: .untracked, path: "notes/todo.md"),
        ])
        XCTAssertEqual(set.fileCount, 7)
    }

    func testNoUpstreamLeavesAheadBehindNil() {
        let set = GitChanges.parseStatus("# branch.head main\0")
        XCTAssertNil(set.ahead)
        XCTAssertTrue(set.changes.isEmpty)
    }

    func testParsesNumstatWithRenamesAndBinaries() {
        let out = "3\t1\tsrc/a.ts\0-\t-\tlogo.png\05\t5\t\0docs/old.md\0docs/new.md\0"
        let stats = GitChanges.parseNumstat(out)
        XCTAssertEqual(stats["src/a.ts"]?.0, 3)
        XCTAssertEqual(stats["src/a.ts"]?.1, 1)
        XCTAssertNotNil(stats["logo.png"])
        XCTAssertNil(stats["logo.png"]?.0 ?? nil)
        XCTAssertEqual(stats["docs/new.md"]?.0, 5)
        XCTAssertNil(stats["docs/old.md"])
    }

    func testLoadsARealRepository() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gitchanges-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        func git(_ args: String...) { _ = Worktrees.runGit(args: ["-c", "user.email=t@t", "-c", "user.name=t"] + args, cwd: dir) }
        git("init", "-q")
        try "one\ntwo\nthree\n".write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
        git("add", "a.txt")
        git("commit", "-q", "-m", "init")
        try "one\n2\nthree\nfour\n".write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
        try "x\ny".write(toFile: dir + "/b.txt", atomically: true, encoding: .utf8)
        try Data([0x00, 0x01]).write(to: URL(fileURLWithPath: dir + "/c.bin"))

        let set = GitChanges.load(checkout: dir)
        XCTAssertTrue(set.isRepo)
        let a = set.changes.first { $0.path == "a.txt" }
        XCTAssertEqual(a?.group, .unstaged)
        XCTAssertEqual(a?.added, 2)
        XCTAssertEqual(a?.deleted, 1)
        let b = set.changes.first { $0.path == "b.txt" }
        XCTAssertEqual(b?.group, .untracked)
        XCTAssertEqual(b?.added, 2)
        XCTAssertEqual(set.changes.first { $0.path == "c.bin" }?.isBinary, true)

        _ = GitChanges.stage(a!, checkout: dir)
        XCTAssertEqual(GitChanges.load(checkout: dir).changes.first { $0.path == "a.txt" }?.group, .staged)
        _ = GitChanges.unstageAll(checkout: dir)
        XCTAssertEqual(GitChanges.load(checkout: dir).changes.first { $0.path == "a.txt" }?.group, .unstaged)
    }

    func testOutsideARepository() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gitchanges-none-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        XCTAssertFalse(GitChanges.load(checkout: dir).isRepo)
    }
}
