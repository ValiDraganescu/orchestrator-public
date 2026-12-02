import CoreGraphics
import XCTest
@testable import OrchestratorCore

/// Layout is a pure function, so most of these build a tree by hand and assert
/// on geometry. The binary-file case goes through the real scanner instead —
/// that the scanner produces a zero-line node and the layout then refuses to
/// draw it is exactly the seam worth regressing.
final class TreemapLayoutTests: XCTestCase {

    // MARK: - Tree building helpers

    /// A file node with a line count; bytes default to roughly 30 per line so
    /// tooltips have something to format.
    private func file(_ name: String, lines: Int, bytes: Int? = nil) -> TreemapNode {
        let node = TreemapNode(name: name, path: name, isDir: false)
        node.lines = lines
        node.bytes = bytes ?? lines * 30
        node.fileCount = 1
        return node
    }

    /// A folder node aggregating its children, mirroring what the scanner does:
    /// sums, children sorted by lines descending, parent links wired.
    private func folder(_ name: String, _ children: [TreemapNode]) -> TreemapNode {
        let node = TreemapNode(name: name, path: name, isDir: true)
        node.children = children.sorted { $0.lines > $1.lines }
        for child in node.children {
            child.parent = node
            node.lines += child.lines
            node.bytes += child.bytes
            node.fileCount += child.fileCount
        }
        return node
    }

    /// root → a(300: a1 200, a2 100), b(100: b1 100), empty(0 lines).
    private func standardTree() -> TreemapNode {
        let a = folder("a", [file("a1", lines: 200), file("a2", lines: 100)])
        let b = folder("b", [file("b1", lines: 100)])
        let root = folder("root", [a, b, file("empty", lines: 0)])
        return root
    }

    private func tile(_ tiles: [TreemapTile], named name: String) -> TreemapTile? {
        tiles.first { $0.node.name == name }
    }

    // MARK: - Proportionality, containment, overlap

    func testAreasProportionalTilesContainedAndNonOverlapping() throws {
        let root = standardTree()
        let canvas = CGRect(x: 0, y: 0, width: 800, height: 600)
        let tiles = TreemapLayout.layout(root: root, in: canvas)

        let rootTile = try XCTUnwrap(tiles.first)
        XCTAssertEqual(rootTile.depth, 0)
        XCTAssertTrue(rootTile.node === root, "preorder: the zoom root comes first")
        XCTAssertEqual(rootTile.rect, canvas)

        // "a" has 3× the lines of "b", so 3× the area.
        let aTile = try XCTUnwrap(tile(tiles, named: "a"))
        let bTile = try XCTUnwrap(tile(tiles, named: "b"))
        let aArea = aTile.rect.width * aTile.rect.height
        let bArea = bTile.rect.width * bTile.rect.height
        XCTAssertEqual(Double(aArea / bArea), 3.0, accuracy: 0.03, "within 1% of 3×")

        // Zero-line children are never laid out.
        XCTAssertNil(tile(tiles, named: "empty"))

        // Depth-2 tiles sit inside their parent's rect.
        for child in ["a1", "a2"] {
            let childTile = try XCTUnwrap(tile(tiles, named: child))
            XCTAssertEqual(childTile.depth, 2)
            XCTAssertTrue(
                aTile.rect.insetBy(dx: -0.01, dy: -0.01).contains(childTile.rect),
                "\(child) escaped its parent")
        }
        let b1Tile = try XCTUnwrap(tile(tiles, named: "b1"))
        XCTAssertTrue(bTile.rect.insetBy(dx: -0.01, dy: -0.01).contains(b1Tile.rect))

        // Siblings never overlap with positive area.
        assertNoOverlap([aTile, bTile])
        assertNoOverlap([try XCTUnwrap(tile(tiles, named: "a1")),
                         try XCTUnwrap(tile(tiles, named: "a2"))])
    }

    private func assertNoOverlap(_ tiles: [TreemapTile], file: StaticString = #filePath, line: UInt = #line) {
        for (i, lhs) in tiles.enumerated() {
            for rhs in tiles.dropFirst(i + 1) {
                let overlap = lhs.rect.intersection(rhs.rect)
                let area = overlap.isNull ? 0 : overlap.width * overlap.height
                XCTAssertLessThan(
                    Double(area), 0.01,
                    "\(lhs.node.name) overlaps \(rhs.node.name)", file: file, line: line)
            }
        }
    }

    func testEveryTileFitsInsideItsParentTile() throws {
        let root = standardTree()
        let tiles = TreemapLayout.layout(root: root, in: CGRect(x: 0, y: 0, width: 800, height: 600))

        for tile in tiles where tile.depth > 0 {
            let parent = try XCTUnwrap(tile.node.parent)
            let parentTile = try XCTUnwrap(tiles.first { $0.node === parent })
            XCTAssertTrue(
                parentTile.rect.insetBy(dx: -0.01, dy: -0.01).contains(tile.rect),
                "\(tile.node.name) escaped \(parent.name)")
        }
    }

    // MARK: - Context-menu target

    /// The zoom root is laid out as a depth-0 tile covering the whole canvas,
    /// so `deepestTile` hits it over the padding between tiles — the point of
    /// `menuNode` is that such a hit is "no tile here", not "the zoom root".
    func testMenuNodeIgnoresTheDepthZeroZoomRootHit() throws {
        let root = standardTree()
        let canvas = CGRect(x: 0, y: 0, width: 800, height: 600)
        let tiles = TreemapLayout.layout(root: root, in: canvas)

        // The very corner of the canvas is padding: the only tile containing
        // it is the depth-0 zoom root.
        let hit = try XCTUnwrap(TreemapLayout.deepestTile(tiles, at: CGPoint(x: 0.5, y: 0.5)))
        XCTAssertEqual(hit.depth, 0, "precondition: the corner hits only the zoom root")
        XCTAssertTrue(hit.node === root)

        XCTAssertNil(
            TreemapLayout.menuNode(hoverPath: hit.node.path, hoverDepth: hit.depth, tree: root),
            "a depth-0 hit must offer no menu items")
    }

    func testMenuNodeResolvesARealTileAndAMiss() throws {
        let root = standardTree()
        let tiles = TreemapLayout.layout(root: root, in: CGRect(x: 0, y: 0, width: 800, height: 600))

        // A hit on a real tile resolves to that node.
        let aTile = try XCTUnwrap(tile(tiles, named: "a"))
        let resolved = TreemapLayout.menuNode(
            hoverPath: aTile.node.path, hoverDepth: aTile.depth, tree: root)
        XCTAssertTrue(resolved === aTile.node)

        // No hover at all (pointer outside the canvas) resolves to nil.
        XCTAssertNil(TreemapLayout.menuNode(hoverPath: nil, hoverDepth: 0, tree: root))
        // As does a hit with no tree to resolve against.
        XCTAssertNil(TreemapLayout.menuNode(hoverPath: "a", hoverDepth: 1, tree: nil))
    }

    // MARK: - Depth

    /// root → l1 → l2 → l3 → f.txt, 10 lines at every level.
    private func chainTree() -> TreemapNode {
        let leaf = file("f.txt", lines: 10)
        let l3 = folder("l3", [leaf])
        let l2 = folder("l2", [l3])
        let l1 = folder("l1", [l2])
        return folder("root", [l1])
    }

    func testOnlyTwoLevelsBelowTheZoomRootAreLaidOut() throws {
        let root = chainTree()
        let canvas = CGRect(x: 0, y: 0, width: 800, height: 600)

        let fromRoot = TreemapLayout.layout(root: root, in: canvas)
        XCTAssertEqual(tile(fromRoot, named: "root")?.depth, 0)
        XCTAssertEqual(tile(fromRoot, named: "l1")?.depth, 1)
        XCTAssertEqual(tile(fromRoot, named: "l2")?.depth, 2)
        XCTAssertNil(tile(fromRoot, named: "l3"), "maxDepth 2 stops here")
        XCTAssertNil(tile(fromRoot, named: "f.txt"))

        // Zooming into l1 shifts the window two levels down the same chain.
        let l1 = try XCTUnwrap(root.node(atPath: "l1"))
        let fromL1 = TreemapLayout.layout(root: l1, in: canvas)
        XCTAssertEqual(tile(fromL1, named: "l1")?.depth, 0)
        XCTAssertEqual(tile(fromL1, named: "l2")?.depth, 1)
        XCTAssertEqual(tile(fromL1, named: "l3")?.depth, 2)
        XCTAssertNil(tile(fromL1, named: "f.txt"))
    }

    // MARK: - Hit testing

    func testDeepestTileWins() throws {
        let root = standardTree()
        let canvas = CGRect(x: 0, y: 0, width: 800, height: 600)
        let tiles = TreemapLayout.layout(root: root, in: canvas)

        let a1 = try XCTUnwrap(tile(tiles, named: "a1"))
        let point = CGPoint(x: a1.rect.midX, y: a1.rect.midY)
        let hit = try XCTUnwrap(TreemapLayout.deepestTile(tiles, at: point))
        XCTAssertEqual(hit.node.name, "a1", "not the parent, not the root")
        XCTAssertEqual(hit.depth, 2)

        XCTAssertNil(TreemapLayout.deepestTile(tiles, at: CGPoint(x: -5, y: -5)))
        XCTAssertNil(TreemapLayout.deepestTile(tiles, at: CGPoint(x: 900, y: 700)))
    }

    // MARK: - Formatting

    func testFormatLinesAndBytes() {
        XCTAssertEqual(TreemapLayout.formatLines(0), "0")
        XCTAssertEqual(TreemapLayout.formatLines(999), "999")
        XCTAssertEqual(TreemapLayout.formatLines(1000), "1.0k")
        XCTAssertEqual(TreemapLayout.formatLines(1234), "1.2k")

        XCTAssertEqual(TreemapLayout.formatBytes(512), "512 B")
        XCTAssertEqual(TreemapLayout.formatBytes(2048), "2.0 KB")
        XCTAssertEqual(TreemapLayout.formatBytes(1 << 20), "1.0 MB")
    }

    func testSubtitleAndTooltip() {
        let leaf = file("b1", lines: 87, bytes: 2048)
        var kids = [leaf]
        for i in 0..<33 { kids.append(file("f\(i)", lines: 0)) }
        let dir = folder("a", kids)
        dir.lines = 1234   // folder totals, as the scanner would aggregate them

        XCTAssertEqual(TreemapLayout.subtitle(for: dir), "1.2k lines · 34 files")
        XCTAssertEqual(TreemapLayout.subtitle(for: leaf), "87 lines")

        let fileTip = TreemapLayout.tooltip(for: leaf)
        XCTAssertTrue(fileTip.hasPrefix("b1\n"))
        XCTAssertTrue(fileTip.hasSuffix("87 lines · 2.0 KB"), fileTip)
        XCTAssertFalse(fileTip.contains("files"), "a file has no file count")

        let dirTip = TreemapLayout.tooltip(for: dir)
        XCTAssertTrue(dirTip.hasSuffix("· 34 files"), dirTip)
    }

    // MARK: - Label fit

    func testLabelFitRules() {
        let title = CGSize(width: 60, height: 16)
        let subtitle = CGSize(width: 80, height: 14)

        XCTAssertEqual(
            TreemapLayout.labelFit(tileSize: CGSize(width: 20, height: 40),
                                   titleSize: title, subtitleSize: subtitle), .none,
            "too narrow")
        XCTAssertEqual(
            TreemapLayout.labelFit(tileSize: CGSize(width: 40, height: 10),
                                   titleSize: title, subtitleSize: subtitle), .none,
            "too short")
        XCTAssertEqual(
            TreemapLayout.labelFit(tileSize: CGSize(width: 100, height: 40),
                                   titleSize: title, subtitleSize: subtitle), .titleAndSubtitle)
        XCTAssertEqual(
            TreemapLayout.labelFit(tileSize: CGSize(width: 100, height: 20),
                                   titleSize: title, subtitleSize: subtitle), .titleOnly,
            "no room under the title")
        XCTAssertEqual(
            TreemapLayout.labelFit(tileSize: CGSize(width: 100, height: 40),
                                   titleSize: CGSize(width: 120, height: 16),
                                   subtitleSize: subtitle), .none,
            "title wider than the tile")
        XCTAssertEqual(
            TreemapLayout.labelFit(tileSize: CGSize(width: 70, height: 40),
                                   titleSize: title, subtitleSize: subtitle), .titleOnly,
            "subtitle wider than the tile")
    }

    // MARK: - Binary files, end to end through the scanner

    func testBinaryFilesAreScannedAtZeroLinesAndProduceNoTile() async throws {
        let root = NSTemporaryDirectory() + "treemap-layout-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }

        try "one\ntwo\nthree\n".write(toFile: root + "/text.txt", atomically: true, encoding: .utf8)
        var binary = [UInt8](repeating: 0x41, count: 100)
        binary[10] = 0                                  // NUL inside the first 8 KB
        FileManager.default.createFile(atPath: root + "/img.bin", contents: Data(binary))

        let result = await TreemapScanner(rootPath: root).scan(
            exclusions: TreemapExclusions.compile([]))

        let binaryNode = try XCTUnwrap(result.root.node(atPath: "img.bin"))
        XCTAssertEqual(binaryNode.lines, 0, "binary files count as zero lines")
        XCTAssertEqual(result.binaryCount, 1)

        let tiles = TreemapLayout.layout(
            root: result.root, in: CGRect(x: 0, y: 0, width: 800, height: 600))
        XCTAssertFalse(tiles.contains { $0.node === binaryNode }, "no tile for a zero-line node")
        XCTAssertTrue(tiles.contains { $0.node.name == "text.txt" }, "the text file is drawn")
    }
}
