import Foundation
import ImageIO
import MCP
import OrchestratorShared
import UniformTypeIdentifiers

/// `docs_*` — Project docs (Library ▸ Features / Knowledge / Issues) as every
/// Orchestrator agent sees them. The app answers over the control socket
/// (`ProjectDocsControlHandlers` in `OrchestratorProjectDocs`); this file is
/// the MCP surface: the tool descriptions, and a relay that forwards the
/// arguments as they are plus the caller's `session_id`.
enum ProjectDocsTools {
    static let names: Set<String> = [
        "docs_info", "docs_feature_list", "docs_feature_create", "docs_feature_claim",
        "docs_kb_search", "docs_kb_show", "docs_kb_new", "docs_check",
        "docs_issues", "docs_issue_thread", "docs_comments", "docs_comment_reply", "docs_page_shot",
        "docs_project_tree",
        "docs_kb_usage",
    ]

    private static func prop(_ type: String, _ description: String) -> Value {
        .object(["type": .string(type), "description": .string(description)])
    }

    private static func schema(_ properties: [String: Value], required: [String] = []) -> Value {
        var s: [String: Value] = ["type": .string("object"), "properties": .object(properties)]
        if !required.isEmpty { s["required"] = .array(required.map { .string($0) }) }
        return .object(s)
    }

    private static let feature = prop("string", "The feature's id: its folder name under features/ (kebab-case).")

    static let catalog: [Tool] = [
        Tool(name: "docs_info",
             description: "Where this project's docs are. Call it first. Returns {state: ready | not_set_up | legacy_folder_on_main, path, features_path, knowledge_path, issues_path, profile_path, branch, leftovers?}. `leftovers` is there only after a migration, while tracked code files still point at the old docs folder (files that read a docs file, mentions, the CLAUDE.md import, the old supervisor skill): fix those in your code branch. The docs (the profile project.md, features/<feature>/, knowledge/<slug>.md, issues/) live in ONE folder shared by every checkout and worktree: read and edit them as plain files under `path`, by absolute path, with your ordinary file tools. Never a copy inside your worktree, never git in that folder: the app commits every change on its own. When state is not ready, the other docs_* tools are refused: tell the operator to set the docs up in Library ▸ Features.",
             inputSchema: schema([:])),
        Tool(name: "docs_feature_list",
             description: "The project's features, newest first: {features: [{id, title, started, status, done, owner?, owned_by_you?}], count}. `owner` is the agent session that claimed the feature. A feature's files are in <features_path>/<id>/.",
             inputSchema: schema([:])),
        Tool(name: "docs_feature_create",
             description: "Create features/<feature>/ from the app's template (feature.md, design/, how-it-works.html, decisions.md, security.md, resolved-issues.md, shots/). Never overwrites: on an existing folder it only adds the template files that are missing. Returns {feature, path, written, kept?}. Then fill the files in by editing them.",
             inputSchema: schema([
                "feature": prop("string", "The new feature's id, kebab-case (a-z, 0-9, -): the folder name."),
                "title": prop("string", "The feature's title (feature.md's heading). Default: the id as a sentence."),
                "summary": prop("string", "One sentence: what the feature adds."),
             ], required: ["feature"])),
        Tool(name: "docs_feature_claim",
             description: "Become the feature's owner: from now on each comment the operator leaves on it in Library ▸ Features arrives in your channel as a task, which you answer with docs_comment_reply. One owner per feature; claiming replaces the previous one. Returns {feature, owner, previous_owner?, open_comments} — the open comments are yours to answer now.",
             inputSchema: schema(["feature": feature], required: ["feature"])),
        Tool(name: "docs_kb_search",
             description: "Search the knowledge base (knowledge/*.md), ranked: {hits: [{slug, title, summary, area, line?}], count}. Use it before working on an area and before writing a new document.",
             inputSchema: schema([
                "query": prop("string", "Words to look for."),
                "limit": prop("number", "Max hits (default 10, max 30)."),
             ], required: ["query"])),
        Tool(name: "docs_kb_show",
             description: "One knowledge document: {slug, title, summary, area, path, text, linked_from: [{slug, title}]}. Edit it at `path`.",
             inputSchema: schema(["slug": prop("string", "The document's slug: its file name without .md.")], required: ["slug"])),
        Tool(name: "docs_kb_new",
             description: "Start a knowledge document: writes knowledge/<slug>.md with its front matter (summary, area) and title, and updates the index. Refused when the slug exists (update that document instead). Returns {slug, path, close_matches?}: write the body at `path` and link it from a related document. One topic per document.",
             inputSchema: schema([
                "slug": prop("string", "kebab-case file name without .md."),
                "title": prop("string", "The document's title."),
                "summary": prop("string", "One sentence: what the document tells you."),
                "area": prop("string", "The part of the project it belongs to (one word, as the other documents use)."),
             ], required: ["slug", "title", "summary", "area"])),
        Tool(name: "docs_check",
             description: "Problems in the knowledge base: {clean, problems (broken links, missing summary / area, stale index), warnings (documents nothing links to)}. Run it after adding or renaming a document; fix what it lists.",
             inputSchema: schema([:])),
        Tool(name: "docs_issues",
             description: "Use only when the operator asks you to work on the Issues tracker. Rows of the Issues tracker (issues/tasks.md; `archive: true` reads tasks-archive.md): {issues: [{id, title, severity, state, area?, worker?, tags?}], total, truncated?}. `tags` filters (`severity:major, system:cms`: OR within a group, AND across groups), `q` searches id / title / area. Rows are added and changed by editing the table file.",
             inputSchema: schema([
                "tags": prop("string", "Tags, comma-separated (group:value)."),
                "q": prop("string", "Words to find in the id, title or area."),
                "archive": prop("boolean", "Read the archive instead of the open rows (default false)."),
                "limit": prop("number", "Max rows (default 50, max 200)."),
             ])),
        Tool(name: "docs_issue_thread",
             description: "One issue's thread from issues/resolved-issues.md: {id, title, status, resolved, thread (markdown), state?, needs?, done_when?}.",
             inputSchema: schema(["id": prop("string", "The row's id.")], required: ["id"])),
        Tool(name: "docs_comments",
             description: "The operator's comments on a feature and their replies: {comments: [{id, at, author, points_at, anchor?, body, status: open | resolved, waiting_for_agent?, replies?}], count, waiting_for_agent: [ids]}. `waiting_for_agent` are open comments whose last word is the operator's.",
             inputSchema: schema([
                "feature": feature,
                "open_only": prop("boolean", "Leave the resolved ones out (default false)."),
             ], required: ["feature"])),
        Tool(name: "docs_comment_reply",
             description: "Answer a comment: say what you changed, or what you need to know. `resolve: true` settles it (only when what it asked is done). Never edit comments.json yourself. Returns {id, status, replies}.",
             inputSchema: schema([
                "feature": feature,
                "id": prop("string", "The comment's id (c1, c2, …)."),
                "text": prop("string", "Your reply."),
                "resolve": prop("boolean", "Also mark the comment resolved (default false)."),
             ], required: ["feature", "id", "text"])),
        Tool(name: "docs_page_shot",
             description: "A screenshot of a docs page (a design screen, how-it-works.html, any .html or .md in the docs folder), drawn by the app as the Library shows it. Use it for docs pages instead of your own browser: their CSS and scripts come only from the app, so a browser shows them unstyled. Nothing appears on the operator's screen. Returns {file, width, height, theme, cut, note?} and the picture itself (a tall page comes as several pictures, top to bottom). Default file: <docs>/features/<feature>/shots/<page>-<width>-<theme>.png for a feature's page (git-ignored), else a temporary folder. For the screenshot pass call it at 1440, 1280 and 390, light and dark. Product screens are not docs pages: shoot those in a headless browser against the dev server.",
             inputSchema: schema([
                "path": prop("string", "The page, relative to the docs folder: features/<feature>/design/01-screen.html, features/<feature>/how-it-works.html, knowledge/<slug>.md."),
                "width": prop("number", "The page's width in px (default 1440; 320 to 2560). The picture is exactly this wide."),
                "theme": prop("string", "light (default) or dark."),
                "full_page": prop("boolean", "The whole page, top to bottom (default true; cut at 16000 px with a note). false: the first screen only."),
                "output": prop("string", "Where to save the PNG: an absolute path, or one relative to the docs folder. It must end in .png and be inside the docs folder or a temporary folder."),
             ], required: ["path"])),
        Tool(name: "docs_project_tree",
             description: "The project's pages by entry point (Library ▸ Project tree), read from the code on every call: {module, entry_points: [{name, host?, pages}], pages: [{entry, path, file?, features: [{id, title}]}], total, all_pages, truncated?}. `features` are the features whose docs mention the page's path, so it answers \"which feature touched this page\" and \"which pages does this feature cover\". `file` is the page's source, relative to the main checkout. Refused when the profile (project.md) names no `tree` module.",
             inputSchema: schema([
                "q": prop("string", "Narrow the pages: text found in the path, the source file, or a feature's id or title."),
                "limit": prop("number", "Max pages (default 100, max 500)."),
             ])),
        Tool(name: "docs_kb_usage",
             description: "Check what an agent searched for and opened in the knowledge base, e.g. a worker you are reviewing: did it open the documents its brief named before its first code edit? Read-only, this project only, recorded by the app from the docs_* tools and the agents' own file reads, greps and shell commands. Returns {period_days, totals: {searches, empty_searches, opens, writes, agents_that_edited_code, agents_that_read_first, agents_started_with_index}, agents: [{session, agent, searches, opens, writes, code_edits, read_before_first_edit?, started_with_index, opened: [slugs, in the order first opened], queries, last_seen}] (latest first, at most 50), documents: [{slug, opens, agents, last_opened}] (the 20 most opened), never_opened: [slugs]}. `read_before_first_edit` is left out for an agent that never edited code; `code_edits` is the terminal's total. `started_with_index` means the agent was launched with the knowledge index in its prompt, which does not count as reading. `opened` can include INDEX (knowledge/INDEX.md).",
             inputSchema: schema([
                "session": prop("string", "Keep only this agent's row: a terminal's UUID or its name (list_terminals). Left out: every agent of the period."),
                "days": prop("number", "The period, in days up to today (default 30; 1 to 365)."),
             ])),
    ]

    /// How tall one inline picture of a page is, as a multiple of its width: a page taller
    /// than this comes as several pictures, so each stays readable at the size an agent sees.
    static let tileRatio = 1.25
    static let maxTiles = 8

    /// The result as text, then the picture: whole, or cut into tiles from the top.
    static func shotContent(_ result: [String: Any]) -> [Tool.Content] {
        let summary = (try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "ok"
        var out: [Tool.Content] = [VideoWatchTools.text(summary)]
        guard let path = result["file"] as? String,
              let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            out.append(VideoWatchTools.text("(the picture could not be read back; open the file)"))
            return out
        }
        let tile = max(1, Int(Double(image.width) * tileRatio))
        let count = Int((Double(image.height) / Double(tile)).rounded(.up))
        if count <= 1 {
            out.append(jpeg(image) ?? VideoWatchTools.text("(could not encode \(path))"))
            return out
        }
        let shown = min(count, maxTiles)
        for index in 0..<shown {
            let top = index * tile
            let height = min(tile, image.height - top)
            guard let part = image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: height)) else { continue }
            out.append(VideoWatchTools.text("part \(index + 1) of \(count): y \(top)…\(top + height) px"))
            out.append(jpeg(part) ?? VideoWatchTools.text("(could not encode part \(index + 1))"))
        }
        if shown < count {
            out.append(VideoWatchTools.text("Parts \(shown + 1)…\(count) are in the file only: \(path)"))
        }
        return out
    }

    private static func jpeg(_ image: CGImage) -> Tool.Content? {
        var final = image
        let side = max(image.width, image.height)
        if side > VideoWatchTools.inlineMaxSide {
            let scale = Double(VideoWatchTools.inlineMaxSide) / Double(side)
            let (width, height) = (max(1, Int(Double(image.width) * scale)), max(1, Int(Double(image.height) * scale)))
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let scaled = context.makeImage() else { return nil }
            final = scaled
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, final, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return .image(data: (data as Data).base64EncodedString(), mimeType: "image/jpeg", annotations: nil, _meta: nil)
    }
}

extension MCPServer {
    func projectDocsTool(_ name: String, args: [String: MCP.Value]) async -> CallTool.Result {
        var cmdArgs: [String: AnyCodable] = args.mapValues { AnyCodable(DatabaseTools.plain($0)) }
        cmdArgs["session_id"] = AnyCodable(sessionID.uuidString)
        guard name == "docs_page_shot" else { return await relay(cmd: name, args: cmdArgs) }
        let response = await request(OrchestratorShared.Request(cmd: name, args: cmdArgs))
        guard response.ok else { return errorResult(response.error ?? "unknown error") }
        guard let result = response.result?.value as? [String: Any] else { return errorResult("docs_page_shot: no result") }
        return .init(content: ProjectDocsTools.shotContent(result), isError: false)
    }
}
