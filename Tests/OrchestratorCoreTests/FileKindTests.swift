import XCTest
@testable import OrchestratorCore

final class FileKindTests: XCTestCase {
    func testKindsByExtension() {
        XCTAssertEqual(FileKind.of(path: "/r/logo.PNG"), .image)
        XCTAssertEqual(FileKind.of(path: "icon.icns"), .image)
        XCTAssertEqual(FileKind.of(path: "art/hero.svg"), .svg)
        XCTAssertEqual(FileKind.of(path: "spec.pdf"), .pdf)
        XCTAssertEqual(FileKind.of(path: "out/render.mp4"), .video)
        XCTAssertEqual(FileKind.of(path: "voice.m4a"), .audio)
        XCTAssertEqual(FileKind.of(path: "README.md"), .markdown)
        XCTAssertEqual(FileKind.of(path: "Makefile"), .text)
        XCTAssertEqual(FileKind.of(path: "clip.mkv"), .text, "not playable: Quick Look once it isn't UTF-8")
        XCTAssertTrue(FileKind.svg.isMedia)
        XCTAssertFalse(FileKind.markdown.isMedia)
        XCTAssertEqual(FileKind.of(path: "out/review.csv"), .csv)
        XCTAssertEqual(FileKind.of(path: "data.TSV"), .csv)
        XCTAssertEqual(FileKind.of(path: "package.json"), .json)
        XCTAssertEqual(FileKind.of(path: "tsconfig.jsonc"), .json)
        XCTAssertEqual(FileKind.of(path: "config.json5"), .text, "unquoted keys aren't JSON")
        XCTAssertFalse(FileKind.csv.isMedia)
        XCTAssertEqual([FileKind.text, .markdown, .svg, .csv, .json, .image].filter(\.hasViewModes), [.markdown, .svg, .csv, .json])
    }
}
