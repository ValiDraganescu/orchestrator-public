import Foundation
import MCP
import OrchestratorShared

/// `x_*_draft` — agents write X posts and threads as drafts; the user fills
/// them into x.com's composer from the browser extension and posts by hand.
/// The app side is `OrchestratorCore/XDrafts/` (see its CLAUDE.md).
enum XDraftTools {
    static let names: Set<String> = Set(["x_create_draft", "x_update_draft", "x_list_drafts", "x_get_draft", "x_delete_draft"])
        .union(XArticleTools.names)

    private static let postsSchema: MCP.Value = .object([
        "type": .string("array"),
        "description": .string("The posts in order. Each: {text, media?}. `media` is a list of local file paths (absolute, or relative to your working directory): up to 4 images (jpg/png/webp, ≤5 MB) OR 1 GIF (≤15 MB) OR 1 video (mp4/mov, ≤512 MB). On x_update_draft a media entry may also be an existing media id (`m_…`) from x_get_draft to keep that file."),
        "items": .object([
            "type": .string("object"),
            "properties": .object([
                "text": .object(["type": .string("string")]),
                "media": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
            ]),
            "required": .array([.string("text")]),
        ]),
    ])

    static func schema(_ props: [String: MCP.Value], required: [String] = []) -> MCP.Value {
        .object([
            "type": .string("object"),
            "properties": .object(props),
            "required": .array(required.map { .string($0) }),
        ])
    }

    static let catalog: [Tool] = [
        Tool(name: "x_create_draft",
             description: """
             Save an X (x.com) post or thread as a draft for the user. Nothing is posted: the draft appears in the x.com composer under "Orchestrator drafts" (browser extension), where the user fills it in one click and presses Post. `kind`: `post` (one post) or `thread` (several, posted as a self-reply chain); defaults from the number of posts. Media files are validated (exists, allowed type, X size limits, ≤4 images or 1 video per post) and copied into the app's drafts library, so later moving the source file is fine. Each post's text must fit `max_chars` as X counts it (URLs = 23, emoji/CJK = 2) — default 280; pass a larger value only when the user has X Premium. Every problem is reported at once. Returns the draft with its id (`xd_…`).
             """,
             inputSchema: schema([
                "kind": .object(["type": .string("string"), "enum": .array([.string("post"), .string("thread")])]),
                "title": .object(["type": .string("string"), "description": .string("Short label shown in the draft list (default: start of the first post).")]),
                "posts": postsSchema,
                "max_chars": .object(["type": .string("number"), "description": .string("Post length limit (default 280; Premium accounts allow more).")]),
             ], required: ["posts"])),
        Tool(name: "x_update_draft",
             description: "Edit a draft: new `title`, `kind`, `max_chars`, or a full replacement `posts` list (rewrite, reorder, add or drop posts and media; keep a file by passing its media id `m_…`). Posts can't change once the user started posting the draft unless `reset_progress: true`, which also forgets the recorded post links.",
             inputSchema: schema([
                "id": .object(["type": .string("string")]),
                "title": .object(["type": .string("string")]),
                "kind": .object(["type": .string("string"), "enum": .array([.string("post"), .string("thread")])]),
                "posts": postsSchema,
                "max_chars": .object(["type": .string("number")]),
                "reset_progress": .object(["type": .string("boolean")]),
             ], required: ["id"])),
        Tool(name: "x_list_drafts",
             description: "List X drafts (posts, threads and articles), newest first, with status. Posts/threads: `draft`, `posting` (k of n posted, with links) or `posted` (with each post's x.com link). Articles: `draft`, `loaded` (in the user's x.com editor, with `article.edit_url`) or `published` (with `article.published_url`). `status` filters; `include_posts: true` adds the full posts.",
             inputSchema: schema([
                "status": .object(["type": .string("string"), "enum": .array(["draft", "posting", "posted", "loaded", "published"].map { .string($0) })]),
                "include_posts": .object(["type": .string("boolean")]),
             ])),
        Tool(name: "x_get_draft",
             description: "One X draft in full: posts with text, X-weighted character count and media ids, the source agent, status and the x.com link of every posted post. For an article: counts, images, warnings, `edit_url` / `published_url`; `include_content: true` adds the converted editor content and the markdown.",
             inputSchema: schema(["id": .object(["type": .string("string")]),
                                  "include_content": .object(["type": .string("boolean")])], required: ["id"])),
        Tool(name: "x_delete_draft",
             description: "Delete an X draft and its copied media. Posts already on x.com stay there.",
             inputSchema: schema(["id": .object(["type": .string("string")])], required: ["id"])),
    ] + XArticleTools.catalog
}

extension MCPServer {
    func xDraftTool(_ name: String, args: [String: MCP.Value]) async -> CallTool.Result {
        if name == XArticleTools.formatName {
            return .init(content: [.text(text: XArticleFormatSpec.text, annotations: nil, _meta: nil)], isError: false)
        }
        var cmdArgs: [String: AnyCodable] = [:]
        for (k, v) in args where v != .null { cmdArgs[k] = AnyCodable(v.anyValue) }
        cmdArgs["from_session_id"] = AnyCodable(sessionID.uuidString)
        let response = await request(OrchestratorShared.Request(cmd: name, args: cmdArgs))
        guard response.ok else { return errorResult(response.error ?? "unknown error") }
        let result = response.result?.value ?? NSNull()
        var text = "ok"
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]),
           let s = String(data: data, encoding: .utf8) {
            text = s
        }
        if let message = (result as? [String: Any])?["message"] as? String { text = message + "\n\n" + text }
        return .init(content: [.text(text: text, annotations: nil, _meta: nil)], isError: false)
    }
}
