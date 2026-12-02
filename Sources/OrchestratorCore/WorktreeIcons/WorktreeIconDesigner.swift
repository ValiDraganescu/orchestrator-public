import Foundation

/// Asks Claude (`claude -p`, Sonnet, no tools) for a worktree's icon: one
/// call that either reuses a cached icon whose description fits the
/// worktree's name, or draws a new SVG glyph.
public enum WorktreeIconDesigner {
    public enum Decision: Equatable {
        case reuse(id: String, reason: String)
        case new(svg: String, description: String, keywords: [String])
    }

    static let timeout: TimeInterval = 150
    /// Catalog entries sent per call; the most reused first.
    static let maxCatalog = 80

    static let instructions = """
    You design tiny glyph icons for git worktrees in a macOS developer app. The icon is drawn in white on a small \
    colored rounded square (16 to 24 points), next to the worktree's name, in place of a generic branch symbol. \
    It should tell worktrees apart at a glance by depicting what the work is about.

    The user sends the worktree's name and branch, then a CATALOG of icons already drawn for other worktrees \
    (id, what it depicts, keywords). First decide whether one of them fits:
    - Reuse only when that icon would be an obvious, natural choice for THIS name, i.e. it depicts the main \
    concept of the name. A shared word that is not the point of the name (fix, update, feature, refactor, test) is \
    not enough. When unsure, draw a new one.
    - Otherwise draw a new icon.

    Reply with ONLY one JSON object, no markdown fences, no text before or after it. Either
    {"decision":"reuse","id":"<catalog id>","reason":"<why it fits, a few words>"}
    or
    {"decision":"new","description":"<one sentence: what the icon depicts and which kinds of work it suits>",\
    "keywords":["<3 to 8 lowercase concept words>"],"svg":"<the svg>"}

    SVG rules:
    - <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24" fill="none" \
    stroke="#ffffff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">.
    - SF Symbols / Lucide style: bold, simple, centered, readable at 16px. At most 6 shapes, padding of about 2 \
    units inside the viewBox. Fill small solid details with #ffffff only where it helps legibility.
    - White (#ffffff) only. No background shape, no text or letters, no gradients, filters, masks, images, \
    scripts, styles, links or external references.
    - Depict the concept of the name, e.g. "booking-fee-products" → a receipt with a price tag, \
    "slow-tests-fix" → a stopwatch with a check mark, "backend-errors" → a server with a warning sign.
    """

    static let arguments = [
        "-p",
        "--model", "sonnet",
        "--tools", "",
        "--no-session-persistence",
        "--strict-mcp-config",
        "--disable-slash-commands",
        "--output-format", "text",
        "--system-prompt", instructions,
    ]

    /// What Claude sees: the worktree, then the catalog.
    static func input(name: String, branch: String?, catalog: [WorktreeIcon]) -> String {
        var lines = ["Worktree name: \(name)"]
        if let branch, !branch.isEmpty { lines.append("Branch: \(branch)") }
        lines.append("")
        let shown = catalog.sorted { $0.reuseCount > $1.reuseCount }.prefix(maxCatalog)
        if shown.isEmpty {
            lines.append("CATALOG: empty (draw a new icon)")
        } else {
            lines.append("CATALOG:")
            for icon in shown {
                lines.append("- id: \(icon.id) | \(icon.description) | keywords: \(icon.keywords.joined(separator: ", "))")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Ask Claude. Nil when `claude` is missing or the run / reply fails (logged).
    public static func design(name: String, branch: String?, catalog: [WorktreeIcon]) async -> Decision? {
        guard let reply = await ClaudePrint.run(arguments: arguments,
                                                input: input(name: name, branch: branch, catalog: catalog),
                                                timeout: timeout, label: "WorktreeIcons") else { return nil }
        let decision = parse(reply, catalogIDs: Set(catalog.map(\.id)))
        if decision == nil { Log.info("WorktreeIcons: unusable reply \(reply.prefix(300).debugDescription)") }
        return decision
    }

    /// The decision in Claude's reply: the outermost JSON object, with a
    /// reuse naming a real catalog id and a new icon passing `sanitize`.
    static func parse(_ reply: String, catalogIDs: Set<String>) -> Decision? {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
              let json = try? JSONSerialization.jsonObject(with: Data(reply[start...end].utf8)) as? [String: Any],
              let decision = json["decision"] as? String else { return nil }
        switch decision {
        case "reuse":
            guard let id = json["id"] as? String, catalogIDs.contains(id) else { return nil }
            return .reuse(id: id, reason: json["reason"] as? String ?? "")
        case "new":
            guard let raw = json["svg"] as? String, let svg = sanitize(raw),
                  let description = (json["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !description.isEmpty else { return nil }
            let keywords = (json["keywords"] as? [String] ?? []).map { $0.lowercased() }.prefix(12)
            return .new(svg: svg, description: description, keywords: Array(keywords))
        default:
            return nil
        }
    }

    /// The SVG if it is a self-contained drawing: one `<svg>` root, small,
    /// and nothing that runs, loads or embeds anything.
    static func sanitize(_ raw: String) -> String? {
        var svg = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard svg.count < 16_000, svg.hasPrefix("<svg"), svg.hasSuffix("</svg>") else { return nil }
        let lower = svg.lowercased()
        let forbidden = ["<script", "<foreignobject", "<image", "<use", "<style", "href", "url(", "javascript:", "<!entity", "<!doctype"]
        guard !forbidden.contains(where: lower.contains),
              lower.range(of: #"\son[a-z]+\s*="#, options: .regularExpression) == nil else { return nil }
        if !lower.contains("xmlns=") {
            svg = svg.replacingOccurrences(of: "<svg", with: "<svg xmlns=\"http://www.w3.org/2000/svg\"",
                                           range: svg.range(of: "<svg"))
        }
        return svg
    }
}
