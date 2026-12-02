import XCTest
import OrchestratorShared
@testable import OrchestratorCore

final class FileCompareTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("file-compare-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func file(_ name: String, _ text: String) throws -> String {
        let url = dir.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    func testTwoFilesOutsideARepository() throws {
        let lines = (1...20).map { "line \($0)" }
        let a = try file("a.ts", lines.joined(separator: "\n") + "\n")
        var changed = lines
        changed[9] = "line ten"
        let b = try file("b.ts", changed.joined(separator: "\n") + "\n")

        guard case .diff(let diff) = FileCompare.compare(left: a, right: b, languagePath: b) else { return XCTFail("expected a diff") }
        XCTAssertEqual(diff.added, 1)
        XCTAssertEqual(diff.removed, 1)
        XCTAssertEqual(diff.path, b)
        XCTAssertEqual(diff.hunks.flatMap(\.lines).count, 8, "3 lines of context each side")

        guard case .diff(let whole) = FileCompare.compare(left: a, right: b, languagePath: b, context: FileDiff.wholeFileContext) else { return XCTFail("expected a diff") }
        XCTAssertEqual(whole.hunks.flatMap(\.lines).count, 21, "every line, the changed one twice")
    }

    func testIdenticalAndMissing() throws {
        let a = try file("a.txt", "same\n")
        let b = try file("b.txt", "same\n")
        XCTAssertEqual(FileCompare.compare(left: a, right: b, languagePath: b), .identical)
        if case .failed = FileCompare.compare(left: a, right: dir.appendingPathComponent("nope").path, languagePath: a) {} else {
            XCTFail("a missing file fails")
        }
    }

    func testClipboardFileKeepsTheExtension() throws {
        let path = try FileCompare.writeClipboardText("hello", like: "/x/y/z.swift")
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertTrue(path.hasSuffix(".swift"))
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "hello")
    }
}
