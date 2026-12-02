import Foundation

// The X Article editor's content: Draft.js raw state in the snake_case
// shape X's own autosave stores (`blocks` + `entity_map`). Built from
// markdown by `XArticleConverter` and loaded into x.com's editor by the
// extension (`x-article-bridge.js`). See CLAUDE.md in this folder.

public struct XArticleStyleRange: Codable, Equatable, Sendable {
    /// UTF-16 offset into the block's text.
    public var offset: Int
    public var length: Int
    /// `Bold` (X's saved spelling; the editor's own name is `BOLD`).
    public var style: String

    public init(offset: Int, length: Int, style: String) {
        self.offset = offset
        self.length = length
        self.style = style
    }
}

public struct XArticleEntityRange: Codable, Equatable, Sendable {
    /// Index into `XArticleContent.entityMap`.
    public var key: Int
    public var offset: Int
    public var length: Int

    public init(key: Int, offset: Int, length: Int) {
        self.key = key
        self.offset = offset
        self.length = length
    }
}

public struct XArticleBlock: Codable, Equatable, Sendable {
    public var key: String
    /// `unstyled`, `header-two`, `unordered-list-item`,
    /// `ordered-list-item`, `blockquote` or `atomic`.
    public var type: String
    public var text: String
    public var inlineStyleRanges: [XArticleStyleRange]
    public var entityRanges: [XArticleEntityRange]
    public var data: [String: String]

    enum CodingKeys: String, CodingKey {
        case key, type, text, data
        case inlineStyleRanges = "inline_style_ranges"
        case entityRanges = "entity_ranges"
    }

    public init(key: String, type: String, text: String, inlineStyleRanges: [XArticleStyleRange] = [],
                entityRanges: [XArticleEntityRange] = [], data: [String: String] = [:]) {
        self.key = key
        self.type = type
        self.text = text
        self.inlineStyleRanges = inlineStyleRanges
        self.entityRanges = entityRanges
        self.data = data
    }
}

public struct XArticleEntityValue: Codable, Equatable, Sendable {
    /// Always `MARKDOWN` from the converter: code blocks, tables and LaTeX.
    public var type: String
    public var mutability: String
    /// `{markdown: "```lang\n…\n```"}` or a markdown table.
    public var data: [String: String]
}

public struct XArticleEntity: Codable, Equatable, Sendable {
    /// The entity's index as a string ("0", "1", …).
    public var key: String
    public var value: XArticleEntityValue
}

public struct XArticleContent: Codable, Equatable, Sendable {
    public var blocks: [XArticleBlock]
    public var entityMap: [XArticleEntity]

    enum CodingKeys: String, CodingKey {
        case blocks
        case entityMap = "entity_map"
    }

    public init(blocks: [XArticleBlock] = [], entityMap: [XArticleEntity] = []) {
        self.blocks = blocks
        self.entityMap = entityMap
    }

    public var counts: XArticleCounts {
        var byType: [String: Int] = [:]
        for b in blocks { byType[b.type, default: 0] += 1 }
        return XArticleCounts(blocks: blocks.count, byType: byType, markdownEntities: entityMap.count,
                              imageMarkers: blocks.filter { XArticleConverter.markerName($0.text) != nil }.count)
    }
}

/// What md2draft.py printed: the numbers `check` compares against.
public struct XArticleCounts: Codable, Equatable, Sendable {
    public var blocks: Int
    public var byType: [String: Int]
    public var markdownEntities: Int
    public var imageMarkers: Int

    public var dict: [String: Any] {
        ["blocks": blocks, "by_type": byType, "markdown_entities": markdownEntities, "image_markers": imageMarkers]
    }
}
