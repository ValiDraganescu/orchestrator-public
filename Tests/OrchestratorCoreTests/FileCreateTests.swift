import Foundation
import XCTest
@testable import OrchestratorCore

final class FileCreateTests: XCTestCase {
    private var dir = ""

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("filecreate-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(atPath: dir)
    }

    private func isDir(_ path: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue
    }

    func testMakesAnEmptyFile() throws {
        let path = try FileCreate.create(.file, name: "  notes.md ", in: dir)
        XCTAssertEqual(path, dir + "/notes.md")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data())
    }

    func testMakesAFolder() throws {
        let path = try FileCreate.create(.folder, name: "src", in: dir)
        XCTAssertTrue(isDir(path))
    }

    func testMakesTheFoldersOnTheWay() throws {
        let path = try FileCreate.create(.file, name: "a/b/c.swift", in: dir)
        XCTAssertTrue(isDir(dir + "/a/b"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    func testNeverOverwrites() throws {
        try "keep".write(toFile: dir + "/x.txt", atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try FileCreate.create(.file, name: "x.txt", in: dir))
        XCTAssertThrowsError(try FileCreate.create(.folder, name: "x.txt", in: dir))
        XCTAssertEqual(try String(contentsOfFile: dir + "/x.txt", encoding: .utf8), "keep")
    }

    func testRefusesNamesThatLeaveTheFolder() {
        XCTAssertNotNil(FileCreate.problem(name: "", in: dir))
        XCTAssertNotNil(FileCreate.problem(name: "   ", in: dir))
        XCTAssertNotNil(FileCreate.problem(name: "/etc/x", in: dir))
        XCTAssertNotNil(FileCreate.problem(name: "../x", in: dir))
        XCTAssertNotNil(FileCreate.problem(name: "a/../../x", in: dir))
        XCTAssertNotNil(FileCreate.problem(name: "a//b", in: dir))
        XCTAssertNotNil(FileCreate.problem(name: "a/", in: dir))
        XCTAssertNil(FileCreate.problem(name: ".env", in: dir))
    }

    func testTopmostNewIsWhatUndoTrashes() throws {
        try FileManager.default.createDirectory(atPath: dir + "/a", withIntermediateDirectories: true)
        XCTAssertEqual(FileCreate.topmostNew(name: "a/b/c.swift", in: dir), dir + "/a/b")
        XCTAssertEqual(FileCreate.topmostNew(name: "z.txt", in: dir), dir + "/z.txt")
    }
}
