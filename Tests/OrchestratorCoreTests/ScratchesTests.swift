import XCTest
@testable import OrchestratorCore

final class ScratchesTests: XCTestCase {
    private var dir: String!

    override func setUpWithError() throws {
        dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("scratches-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: dir)
    }

    func testScratchesAreNumberedPerExtensionAndNeverOverwritten() throws {
        let store = ScratchStore(directory: dir)
        let first = try store.create(ext: "py")
        try "keep me".write(toFile: first, atomically: true, encoding: .utf8)
        let second = try store.create(ext: "py")
        let third = try store.create(ext: "py")
        let other = try store.create(ext: "json")
        XCTAssertEqual((first as NSString).lastPathComponent, "scratch.py")
        XCTAssertEqual((second as NSString).lastPathComponent, "scratch_1.py")
        XCTAssertEqual((third as NSString).lastPathComponent, "scratch_2.py")
        XCTAssertEqual((other as NSString).lastPathComponent, "scratch.json")
        XCTAssertEqual(try String(contentsOfFile: first, encoding: .utf8), "keep me")
        XCTAssertEqual(store.list().count, 4)
    }

    func testListIsMostRecentlyModifiedFirst() throws {
        let store = ScratchStore(directory: dir)
        let old = try store.create(ext: "txt")
        let new = try store.create(ext: "md")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: old)
        XCTAssertEqual(store.list().map(\.path), [new, old])
    }

    func testMatchingRanksExactThenPrefixThenContained() {
        XCTAssertEqual(ScratchLanguage.matching("py").first?.ext, "py")
        XCTAssertEqual(ScratchLanguage.matching(".ts").first?.ext, "ts")
        XCTAssertEqual(ScratchLanguage.matching("type").first?.name, "TypeScript")
        // A word of the name ("Shell Script") beats a substring ("JavaScript").
        let script = ScratchLanguage.matching("script").map(\.ext)
        XCTAssertEqual(Set(script.prefix(2)), ["kts", "sh"])
        XCTAssertTrue(script.contains("js"))
    }

    func testAnyTypedExtensionCanBeMade() {
        let rows = ScratchLanguage.matching("hcl")
        XCTAssertEqual(rows.last, ScratchLanguage(name: ".hcl file", ext: "hcl"))
        XCTAssertFalse(ScratchLanguage.matching("json").contains { $0.name == ".json file" })
        XCTAssertNil(ScratchLanguage.typedExtension("a/b"))
        XCTAssertNil(ScratchLanguage.typedExtension("two words"))
    }

    func testEmptyQueryPutsRecentsFirst() {
        let rows = ScratchLanguage.matching("", recent: ["sql", "hcl"])
        XCTAssertEqual(rows.prefix(3).map(\.ext), ["sql", "hcl", "txt"])
        XCTAssertEqual(rows.filter { $0.ext == "sql" }.count, 1)
    }

    func testRecentsKeepTheLastFiveDistinct() {
        let defaults = UserDefaults(suiteName: "scratch-recents-\(UUID().uuidString)")!
        for ext in ["a", "b", "c", "d", "e", "f", "c"] { ScratchRecents.note(ext, defaults) }
        XCTAssertEqual(ScratchRecents.load(defaults), ["c", "f", "e", "d", "b"])
    }
}
