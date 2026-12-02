import Foundation

/// Article commands: `x_create_article_draft`, `x_update_article_draft`
/// (agents) and `x_article_mark` (extension: loaded / published / draft).
/// The format spec agents write against is `XArticleFormatSpec`, served by
/// `orc mcp`'s `x_article_format` without a round trip here.
extension XDraftCommands {
    /// nil when `cmd` isn't an article command.
    static func runArticle(_ cmd: String, args: [String: Any], caller: Caller, store: XDraftStore) throws -> [String: Any]? {
        switch cmd {
        case "x_create_article_draft":
            let draft = try store.createArticle(articleInput(args), creator: caller.creator, projectRoot: caller.projectRoot)
            return articleReply(draft, verb: "saved")

        case "x_update_article_draft":
            let id = try requiredID(args)
            let draft = try store.updateArticle(id, articleInput(args), resetProgress: args["reset_progress"] as? Bool ?? false,
                                                projectRoot: caller.projectRoot)
            return articleReply(draft, verb: "updated")

        case "x_article_mark":
            let id = try requiredID(args)
            guard let raw = args["state"] as? String, let mark = XArticleMark(rawValue: raw) else {
                throw XDraftError.invalid(["state must be draft, loaded or published"])
            }
            let draft = try store.markArticle(id, mark, url: args["url"] as? String)
            return ["draft": draftDict(draft, full: true)]

        default:
            return nil
        }
    }

    static func articleInput(_ args: [String: Any]) -> XArticleInput {
        XArticleInput(title: args["title"] as? String, markdown: args["markdown"] as? String,
                      markdownPath: args["markdown_path"] as? String, headerImage: args["header_image"] as? String)
    }

    /// The draft plus what md2draft printed: counts, then the warnings.
    static func articleReply(_ draft: XDraft, verb: String) -> [String: Any] {
        guard let a = draft.article else { return ["draft": draftDict(draft, full: true)] }
        let c = a.content.counts
        let types = c.byType.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        var message = "Article \(draft.id) \(verb) · \(c.blocks) blocks (\(types)) · \(c.markdownEntities) MARKDOWN entities · " +
            "\(c.imageMarkers) image markers · header \(a.header == nil ? "none" : "yes")."
        if !a.warnings.isEmpty {
            message += "\nWarnings:\n" + a.warnings.map { "- \($0)" }.joined(separator: "\n")
        }
        message += "\nThe user loads it on x.com/compose/articles from the amber “Orchestrator drafts” button and publishes it."
        return ["draft": draftDict(draft, full: true), "counts": c.dict, "warnings": a.warnings, "message": message]
    }

    static func articlePreview(_ a: XDraftArticle) -> String {
        a.content.blocks.first { $0.type == "unstyled" && XArticleConverter.markerName($0.text) == nil }?.text ?? ""
    }

    private static let isoDate: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func articleDict(_ a: XDraftArticle, full: Bool, includeContent: Bool) -> [String: Any] {
        func media(_ m: XDraftMedia) -> [String: Any] {
            ["id": m.id, "name": m.name, "type": m.type.rawValue, "mime": m.mime, "bytes": Int(m.bytes), "source_path": m.sourcePath]
        }
        var d: [String: Any] = [
            "counts": a.content.counts.dict,
            "image_count": a.images.count,
            "has_header": a.header != nil,
            "warning_count": a.warnings.count,
        ]
        if let v = a.editURL { d["edit_url"] = v }
        if let v = a.publishedURL { d["published_url"] = v }
        if let v = a.loadedAt { d["loaded_at"] = isoDate.string(from: v) }
        if let v = a.publishedAt { d["published_at"] = isoDate.string(from: v) }
        if full {
            if let h = a.header { d["header"] = media(h) }
            d["images"] = a.images.map { img -> [String: Any] in
                ["name": img.name, "marker": XArticleConverter.marker(img.name), "alt": img.alt, "media": media(img.media)]
            }
            d["warnings"] = a.warnings
            if let p = a.sourcePath { d["source_path"] = p }
        }
        if includeContent {
            d["content"] = contentDict(a.content)
            d["markdown"] = a.markdown
        }
        return d
    }

    /// `XArticleContent` as plain JSON objects (the wire carries `Any`).
    static func contentDict(_ c: XArticleContent) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(c),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }
}
