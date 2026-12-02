import CoreGraphics
import XCTest
@testable import OrchestratorCore

/// The palette is a rule about `topIndex` and depth, so these assert the
/// numbers directly — no rendering involved.
final class TreemapColorsTests: XCTestCase {

    private func node(_ name: String, isDir: Bool, topIndex: Int) -> TreemapNode {
        let node = TreemapNode(name: name, path: name, isDir: isDir)
        node.topIndex = topIndex
        return node
    }

    func testOneHuePerTopLevelFolder() {
        for index in 0..<3 {
            let fill = TreemapColors.fill(
                for: node("top\(index)", isDir: true, topIndex: index),
                depth: 1, topCount: 3)
            XCTAssertEqual(fill.hue, Double(index) / 3.0, accuracy: 1e-12)
            XCTAssertEqual(fill.saturation, 0.35, accuracy: 1e-12)
            XCTAssertEqual(fill.brightness, 0.81, accuracy: 1e-12, "0.88 − 0.07·1")
        }
    }

    func testFilesInheritTheirFoldersHueAsAPaleWash() {
        let fill = TreemapColors.fill(
            for: node("f.swift", isDir: false, topIndex: 1), depth: 2, topCount: 3)
        XCTAssertEqual(fill.hue, 1.0 / 3.0, accuracy: 1e-12)
        XCTAssertEqual(fill.saturation, 0.18, accuracy: 1e-12)
        XCTAssertEqual(fill.brightness, 0.97, accuracy: 1e-12)
    }

    func testFoldersDarkenWithDepthDownToAFloor() {
        let depth2 = TreemapColors.fill(for: node("d", isDir: true, topIndex: 0), depth: 2, topCount: 3)
        XCTAssertEqual(depth2.brightness, 0.88 - 0.14, accuracy: 1e-12)

        let deep = TreemapColors.fill(for: node("d", isDir: true, topIndex: 0), depth: 20, topCount: 3)
        XCTAssertEqual(deep.brightness, 0.45, accuracy: 1e-12, "floored, never mud")
    }

    func testRootAndRootLevelFilesAreGray() {
        let root = TreemapColors.fill(for: node("root", isDir: true, topIndex: -1), depth: 0, topCount: 3)
        XCTAssertEqual(root.saturation, 0)
        XCTAssertEqual(root.brightness, 0.92, accuracy: 1e-12)

        let rootFile = TreemapColors.fill(
            for: node("README.md", isDir: false, topIndex: -1), depth: 1, topCount: 3)
        XCTAssertEqual(rootFile.saturation, 0, "no top-level folder, no hue")
        XCTAssertEqual(rootFile.brightness, 0.80, accuracy: 1e-12)
    }

    func testTopCountOfZeroDoesNotDivideByZero() {
        let fill = TreemapColors.fill(for: node("a", isDir: true, topIndex: 0), depth: 1, topCount: 0)
        XCTAssertEqual(fill.hue, 0)
    }

}
