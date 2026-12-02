import Foundation
import XCTest
@testable import OrchestratorCore

final class FileTrashTests: XCTestCase {
    private var dir = ""
    private var bin = ""

    override func setUp() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("filetrash-\(UUID().uuidString)").path
        dir = base + "/repo"
        bin = base + "/trash"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(atPath: (dir as NSString).deletingLastPathComponent)
    }

    /// A Trash in the test's temp folder, never the user's.
    private var trash: FileTrash {
        let bin = bin
        return FileTrash { url in
            let landed = URL(fileURLWithPath: bin).appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: landed)
            return landed
        }
    }

    private func touch(_ relative: String) throws -> String {
        let path = dir + "/" + relative
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "x".write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    func testTopLevelDropsWhatASelectedFolderTakesAlong() {
        XCTAssertEqual(
            FileTrash.topLevel(["/r/src/a.swift", "/r/src", "/r/src2/b", "/r/README.md", "/r/src"]),
            ["/r/README.md", "/r/src", "/r/src2/b"]
        )
    }

    func testMovesFilesAndFoldersAndPutsThemBack() throws {
        let file = try touch("README.md")
        let nested = try touch("src/deep/a.swift")
        let folder = dir + "/src"
        let moved = trash.moveToTrash([file, folder, nested])
        XCTAssertEqual(moved.failures, [])
        XCTAssertEqual(moved.moved.map(\.original), [file, folder])
        XCTAssertFalse(exists(file))
        XCTAssertFalse(exists(folder))

        let back = trash.restore(moved.moved)
        XCTAssertEqual(back.failures, [])
        XCTAssertTrue(exists(file))
        XCTAssertTrue(exists(nested))
    }

    func testRestoreNeverOverwritesWhatTookThePlace() throws {
        let file = try touch("a.txt")
        let moved = trash.moveToTrash([file])
        try "new".write(toFile: file, atomically: true, encoding: .utf8)
        let back = trash.restore(moved.moved)
        XCTAssertEqual(back.moved, [])
        XCTAssertEqual(back.failures.count, 1)
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), "new")
        XCTAssertTrue(exists(moved.moved[0].trashed), "the trashed copy stays in the Trash")
    }

    func testAMissingItemIsReportedAndTheRestStillMove() throws {
        let file = try touch("a.txt")
        let result = trash.moveToTrash([file, dir + "/gone.txt"])
        XCTAssertEqual(result.moved.map(\.original), [file])
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(result.failures[0].hasPrefix("gone.txt:"))
    }
}
