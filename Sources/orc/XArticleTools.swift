import Foundation
import MCP
import OrchestratorShared

/// X Article drafts: `x_article_format` (the markdown dialect, answered
/// here from `XArticleFormatSpec`), `x_create_article_draft`,
/// `x_update_article_draft`. Status and links come from `x_get_draft` /
/// `x_list_drafts`. Dispatched by `MCPServer.xDraftTool`.
enum XArticleTools {
    static let formatName = "x_article_format"
    static let names: Set<String> = [formatName, "x_create_article_draft", "x_update_article_draft"]

    private static let common: [String: MCP.Value] = [
        "title": .object(["type": .string("string"), "description": .string("Overrides the markdown's `# ` title.")]),
        "markdown": .object(["type": .string("string"), "description": .string("The article markdown (or use markdown_path).")]),
        "markdown_path": .object(["type": .string("string"), "description": .string("A .md file, absolute or relative to your working directory. Inline image paths resolve against its folder.")]),
        "header_image": .object(["type": .string("string"), "description": .string("The 5:2 cover image (2000×800 recommended; jpg/png/webp ≤5 MB).")]),
    ]

    static let catalog: [Tool] = [
        Tool(name: formatName,
             description: "The exact markdown dialect x_create_article_draft reads and how each construct appears in X's article editor: supported blocks, what's flattened or dropped, what's refused, header and inline image rules. Call it before writing or converting an X Article.",
             inputSchema: XDraftTools.schema([:])),
        Tool(name: "x_create_article_draft",
             description: """
             Save a long-form X Article as a draft for the user. Nothing is published: on x.com/compose/articles the user picks it from the amber "Orchestrator drafts" button, and the extension loads the title, the formatted body, the header image and the inline images into X's own editor. Pass `markdown` or `markdown_path` and optionally `header_image`. Dialect (full spec: x_article_format): `# Title`, `## ` headings, paragraphs, `**bold**`, `-`/`1.` lists, `> ` quotes, fenced code with a language, `|` tables, `$$` LaTeX, `![caption](path.jpg)` alone on a line for inline images; everything after the first `<!--` is left out. Inline code, links, italics, `###` and dividers are flattened with a warning; broken constructs and missing files are refused, each one listed. Media is copied into the drafts library. Returns the draft id (`xd_…`), the block counts by type, the MARKDOWN entity count, the image markers and the warnings.
             """,
             inputSchema: XDraftTools.schema(common)),
        Tool(name: "x_update_article_draft",
             description: "Re-convert an article draft: new `markdown` / `markdown_path` (omit both to keep the current markdown), `title`, `header_image` (\"\" removes it). Unchanged images are kept. A `loaded` article goes back to `draft` and keeps its x.com edit link, so the user reloads it into the same x.com draft. A `published` article needs `reset_progress: true`.",
             inputSchema: XDraftTools.schema(common.merging([
                "id": .object(["type": .string("string")]),
                "reset_progress": .object(["type": .string("boolean")]),
             ]) { a, _ in a }, required: ["id"])),
    ]
}
