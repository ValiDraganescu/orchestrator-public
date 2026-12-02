import Foundation
import XCTest
@testable import OrchestratorCore

/// Markdown → X Article editor content. The golden test pins the port to
/// autocraft's md2draft.py: `x-article-release-builds.expected.json` is
/// its output for the first published article (block keys stripped, since
/// md2draft's are random). Regenerate with
/// `uv run md2draft.py x-article-release-builds.md out.json`.
final class XArticleConverterTests: XCTestCase {
    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: nil)
            ?? Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    }

    private func json(_ content: XArticleContent) throws -> NSDictionary {
        let data = try JSONEncoder().encode(content)
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        obj["blocks"] = (obj["blocks"] as? [[String: Any]] ?? []).map { b -> [String: Any] in
            var b = b
            b.removeValue(forKey: "key")
            return b
        }
        return obj as NSDictionary
    }

    // MARK: - Golden

    func testReleaseBuildsArticleMatchesMd2draft() throws {
        let source = try String(contentsOf: fixture("x-article-release-builds.md"), encoding: .utf8)
        let expected = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture("x-article-release-builds.expected.json"))) as? NSDictionary)
        let result = XArticleConverter.convert(source)
        XCTAssertEqual(result.errors, [])
        let got = try json(result.content)

        let gotBlocks = got["blocks"] as? [NSDictionary] ?? []
        let wantBlocks = expected["blocks"] as? [NSDictionary] ?? []
        XCTAssertEqual(gotBlocks.count, wantBlocks.count)
        for (i, (g, w)) in zip(gotBlocks, wantBlocks).enumerated() where g != w {
            XCTFail("block \(i) differs\n got: \(g)\nwant: \(w)")
            break
        }
        XCTAssertEqual(got["entity_map"] as? NSArray, expected["entity_map"] as? NSArray)

        // md2draft printed: 128 blocks, 18 MARKDOWN entities, 3 image markers.
        let c = result.content.counts
        XCTAssertEqual(c.blocks, 128)
        XCTAssertEqual(c.byType, ["unstyled": 62, "unordered-list-item": 34, "blockquote": 1, "header-two": 9, "atomic": 18, "ordered-list-item": 4])
        XCTAssertEqual(c.markdownEntities, 18)
        XCTAssertEqual(c.imageMarkers, 3)
        XCTAssertEqual(result.title, "One Mac, One Rented Windows Box: Shipping an Unreal Game to Three Platforms [Full Setup]")
        XCTAssertEqual(result.images.map(\.name), ["pipeline", "rounds", "bill"])
        XCTAssertEqual(result.images[0].alt, "One command on the Mac, a machine that lives 28 minutes")
        XCTAssertEqual(result.images[0].path, "ringshadow-release-builds/pipeline.jpg")
        XCTAssertTrue(result.warnings.contains { $0.hasPrefix("inline code has no style") })
    }

    func testBlockKeysAreUnique() throws {
        let source = try String(contentsOf: fixture("x-article-release-builds.md"), encoding: .utf8)
        let keys = XArticleConverter.convert(source).content.blocks.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count)
    }

    // MARK: - md2draft behaviour

    private func convert(_ body: String) -> XArticleConversion {
        XArticleConverter.convert("# Title\n\n> note for the composer\n\n" + body)
    }

    func testTitleAndComposerNoteAreNotBody() {
        let r = convert("Hello.")
        XCTAssertEqual(r.title, "Title")
        XCTAssertEqual(r.content.blocks.map(\.text), ["Hello."])
        XCTAssertTrue(r.warnings.contains { $0.contains("note to the composer") })
    }

    func testEverythingAfterCommentIsDropped() {
        let r = convert("Kept.\n\n<!--\nSources: secret\n-->\nAlso gone.")
        XCTAssertEqual(r.content.blocks.map(\.text), ["Kept."])
    }

    func testParagraphLinesJoinWithSpaces() {
        let r = convert("one\ntwo\n\nthree")
        XCTAssertEqual(r.content.blocks.map(\.text), ["one two", "three"])
    }

    func testBoldRangesUseUTF16Offsets() {
        let r = convert("🚀 go **fast** now")
        let b = r.content.blocks[0]
        XCTAssertEqual(b.text, "🚀 go fast now")
        XCTAssertEqual(b.inlineStyleRanges, [XArticleStyleRange(offset: 6, length: 4, style: "Bold")])
    }

    func testBlockTypes() {
        let r = convert("## Head\n\n- a\n- b\n\n1. one\n2. two\n\n> quoted")
        XCTAssertEqual(r.content.blocks.map(\.type), ["header-two", "unordered-list-item", "unordered-list-item",
                                                      "ordered-list-item", "ordered-list-item", "blockquote"])
        XCTAssertEqual(r.content.blocks.map(\.text), ["Head", "a", "b", "one", "two", "quoted"])
    }

    func testFencedCodeAndTableBecomeMarkdownEntities() {
        let r = convert("Run:\n\n  ```bash\n  make install\n    nested\n  ```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nDone.")
        XCTAssertEqual(r.content.blocks.map(\.type), ["unstyled", "atomic", "atomic", "unstyled"])
        XCTAssertEqual(r.content.entityMap.map { $0.value.data["markdown"] }, ["```bash\nmake install\n  nested\n```", "| a | b |\n|---|---|\n| 1 | 2 |"])
        XCTAssertEqual(r.content.entityMap.map(\.key), ["0", "1"])
        XCTAssertEqual(r.content.blocks[1].entityRanges, [XArticleEntityRange(key: 0, offset: 0, length: 1)])
        XCTAssertEqual(r.content.blocks[1].text, " ")
    }

    func testImageBecomesMarker() {
        let r = convert("Before.\n\n![The pipeline](art/pipeline.jpg)\n\nAfter.")
        XCTAssertEqual(r.content.blocks.map(\.text), ["Before.", "[IMAGE: pipeline]", "After."])
        XCTAssertEqual(r.images, [XArticleImageRef(name: "pipeline", alt: "The pipeline", path: "art/pipeline.jpg", line: 7)])
        XCTAssertEqual(XArticleConverter.markerName("[IMAGE: pipeline]"), "pipeline")
    }

    // MARK: - What the editor can't show

    func testInlineCodeIsDroppedWithWarning() {
        let r = convert("Run `make` now.")
        XCTAssertEqual(r.content.blocks[0].text, "Run make now.")
        XCTAssertTrue(r.warnings.contains { $0.contains("`make`") })
    }

    func testFlattenedConstructsWarn() {
        let r = convert("A [link](https://x.com) and *it* and ~~gone~~.\n\n### Sub\n\n---\n\n- top\n  - nested")
        XCTAssertEqual(r.content.blocks.map(\.text), ["A link (https://x.com) and it and gone.", "Sub", "top", "nested"])
        XCTAssertEqual(r.content.blocks[1].inlineStyleRanges, [XArticleStyleRange(offset: 0, length: 3, style: "Bold")])
        let all = r.warnings.joined(separator: "\n")
        for needle in ["links", "italic", "strikethrough", "Subheading", "divider", "nested"] {
            XCTAssertTrue(all.contains(needle), "no warning about \(needle): \(all)")
        }
        XCTAssertEqual(r.errors, [])
    }

    func testBrokenConstructsAreErrors() {
        let inline = convert("Text with ![x](a.jpg) inside.")
        XCTAssertTrue(inline.errors.contains { $0.contains("inside a paragraph") })
        let trailing = convert("![x](a.jpg) caption")
        XCTAssertTrue(trailing.errors.contains { $0.contains("alone on its line") })
        let video = convert("![x](clip.mp4)")
        XCTAssertTrue(video.errors.contains { $0.contains(".mp4") })
        let dup = convert("![a](one/x.jpg)\n\n![b](two/x.png)")
        XCTAssertTrue(dup.errors.contains { $0.contains("named `x`") })
        let fence = convert("```bash\nnever closed")
        XCTAssertTrue(fence.errors.contains { $0.contains("never closed") })
        let lang = convert("```c++\nx\n```")
        XCTAssertTrue(lang.errors.contains { $0.contains("one word") })
        XCTAssertTrue(XArticleConverter.convert("# Only a title\n").errors.contains { $0.contains("empty") })
    }

    func testLatexBlockIsAMarkdownEntity() {
        let r = convert("$$\nE = mc^2\n$$")
        XCTAssertEqual(r.content.entityMap.first?.value.data["markdown"], "$$\nE = mc^2\n$$")
        XCTAssertTrue(r.warnings.contains { $0.contains("LaTeX") })
    }

    func testNoH1MeansWholeFileIsBody() {
        let r = XArticleConverter.convert("Just a body.")
        XCTAssertNil(r.title)
        XCTAssertEqual(r.content.blocks.map(\.text), ["Just a body."])
    }
}
