import XCTest
@testable import Orchestrator

/// The file tree's arrow keys over a real folder: up / down walk the rows, right opens a folder
/// then steps into it, left closes a folder else goes to the folder the row is in.
@MainActor
final class FileTreeKeyNavigationTests: XCTestCase {
    private var root: String!
    private var model: FileTreeModel!

    override func setUpWithError() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tree-keys-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: url.appendingPathComponent("a/inner"), withIntermediateDirectories: true)
        for file in ["a/one.txt", "a/two.txt", "b.txt", "c.txt"] {
            try Data("x".utf8).write(to: url.appendingPathComponent(file))
        }
        // Listings come back under /private/var; start there.
        let real = try XCTUnwrap(realpath(url.path, nil))
        defer { free(real) }
        root = String(cString: real)
        model = FileTreeModel(rootPath: root)
        model.loadChildren(of: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    /// The visible rows, as the view lists them.
    private var rows: [FileTreeNode] { rows(FileTreeOptions()) }

    private func rows(_ options: FileTreeOptions) -> [FileTreeNode] {
        FileTreeOptions.visibleRows(model: model, marks: GitMarks(), options: options).map(\.node)
    }

    private func press(_ move: FileTreeKeyMove) { model.navigate(move, rows: rows) }
    private func path(_ relative: String) -> String { root + "/" + relative }

    func testUpAndDownWalkTheRowsAndStopAtTheEnds() {
        press(.down)
        XCTAssertEqual(model.selectedPath, path("a"))
        press(.down)
        XCTAssertEqual(model.selectedPath, path("b.txt"))
        press(.down)
        press(.down)
        XCTAssertEqual(model.selectedPath, path("c.txt"))
        press(.up)
        XCTAssertEqual(model.selectedPath, path("b.txt"))
        press(.up)
        press(.up)
        XCTAssertEqual(model.selectedPath, path("a"))
        XCTAssertFalse(model.expanded.contains(path("a")), "walking over a folder leaves it closed")
    }

    func testRightOpensAFolderThenStepsIntoIt() {
        model.selectedPath = path("a")
        press(.right)
        XCTAssertTrue(model.expanded.contains(path("a")))
        XCTAssertEqual(model.selectedPath, path("a"))
        press(.right)
        XCTAssertEqual(model.selectedPath, path("a/inner"))
        press(.down)
        XCTAssertEqual(model.selectedPath, path("a/one.txt"))
        press(.right)
        XCTAssertEqual(model.selectedPath, path("a/one.txt"), "right does nothing on a file")
    }

    func testLeftGoesToTheParentThenClosesIt() {
        model.selectedPath = path("a")
        press(.right)
        press(.right)
        press(.down)
        press(.down)
        XCTAssertEqual(model.selectedPath, path("a/two.txt"))
        press(.left)
        XCTAssertEqual(model.selectedPath, path("a"))
        XCTAssertTrue(model.expanded.contains(path("a")))
        press(.left)
        XCTAssertFalse(model.expanded.contains(path("a")))
        press(.left)
        XCTAssertEqual(model.selectedPath, path("a"), "nothing above the top level")
    }

    func testAMoveDropsTheExtraSelectionAndOpensThroughTheTreesOwnOpener() {
        model.selectedPath = path("b.txt")
        model.extraSelection = [path("c.txt")]
        var opened: [String] = []
        let show = model.navigate(.down, rows: rows) { opened.append($0) }
        XCTAssertEqual(model.selectedPath, path("c.txt"))
        XCTAssertTrue(model.extraSelection.isEmpty)
        XCTAssertEqual(opened, [path("c.txt")])
        XCTAssertEqual(show, path("c.txt"))
    }

    func testHiddenFilesShowOnlyWhenAskedAndTheSelectedOneAlways() throws {
        try Data("x".utf8).write(to: URL(fileURLWithPath: path(".env")))
        try FileManager.default.createDirectory(atPath: path(".cache"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: path(".cache/deep.txt")))
        model.loadChildren(of: root)
        var options = FileTreeOptions()
        XCTAssertTrue(rows(options).contains { $0.name == ".env" })
        options.showHidden = false
        XCTAssertEqual(rows(options).map(\.name), ["a", "b.txt", "c.txt"])
        // A revealed file inside a hidden folder keeps its rows.
        model.reveal(path(".cache/deep.txt"))
        XCTAssertEqual(rows(options).map(\.name), [".cache", "deep.txt", "a", "b.txt", "c.txt"])
    }
}
