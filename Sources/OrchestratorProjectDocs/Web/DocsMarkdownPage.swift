import Foundation
import OrchestratorCore

/// A docs Markdown file as an HTML page, rendered by the app's `MarkdownRenderer` and loaded
/// with the file's `orc-docs` URL as its base, so relative images and links resolve as they do
/// on disk. On top of the renderer: raw HTML blocks (inline SVG, `<details>`…), and a
/// stable id on every heading (`## D4: Retries` → `d4`), which the docs link to.
public enum DocsMarkdownPage {
    /// The whole page. `theme` is the first `data-theme` (`system`, `light`, `dark`).
    public static func html(markdown: String, stripsFrontMatter: Bool = true, theme: String = "system") -> String {
        let rendered = body(markdown: markdown, stripsFrontMatter: stripsFrontMatter)
        // Mermaid only on a page that has a diagram: the library is about 5.7 MB.
        let mermaid = DocsMermaid.hasDiagram(rendered)
            ? "<script src=\"/app/\(DocsMermaid.asset)\"></script>\n<script>\(DocsMermaid.renderScript)\nwindow.__orcMermaid();</script>"
            : ""
        return """
        <!doctype html>
        <html lang="en" data-theme="\(theme)">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <link rel="stylesheet" href="/app/tokens.css">
        <style>\(style)\(DocsMermaid.style)</style>
        </head>
        <body>
        <article class="md">
        \(rendered)
        </article>
        \(mermaid)
        </body>
        </html>
        """
    }

    /// A page that only says something (a file that isn't there yet).
    public static func notice(_ text: String, theme: String = "system") -> String {
        html(markdown: "", theme: theme).replacingOccurrences(
            of: "<article class=\"md\">\n", with: "<article class=\"md\">\n<p class=\"muted\">\(escape(text))</p>")
    }

    /// The rendered body alone.
    public static func body(markdown: String, stripsFrontMatter: Bool = true) -> String {
        let source = stripsFrontMatter ? withoutFrontMatter(markdown) : markdown
        var raw: [String] = []
        let prepared = lift(source, raw: &raw)
        var html = MarkdownRenderer.renderBody(prepared)
        for (index, block) in raw.enumerated() {
            let token = rawToken(index)
            html = html.replacingOccurrences(of: "<p>\(token)</p>", with: block)
            html = html.replacingOccurrences(of: token, with: block)
        }
        return withHeadingIDs(html)
    }

    /// The text below a leading `---` front matter block.
    public static func withoutFrontMatter(_ markdown: String) -> String {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{FEFF}", with: "") == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return markdown }
        return lines[(end + 1)...].joined(separator: "\n")
    }

    // MARK: - What the renderer doesn't do

    private static func rawToken(_ index: Int) -> String { "ORCDOCSRAW\(index)END" }

    private static let rawBlockTags = ["svg", "figure", "img", "details", "div", "picture", "video", "table", "iframe"]
    private static let heading = try! NSRegularExpression(pattern: #"<h([1-6])>(.*?)</h\1>"#, options: [.dotMatchesLineSeparators])
    private static let tag = try! NSRegularExpression(pattern: #"<[^>]+>"#)

    /// Replaces raw HTML blocks (outside code fences) with tokens the renderer passes through;
    /// HTML comments are dropped. Images are the renderer's own.
    private static func lift(_ markdown: String, raw: inout [String]) -> String {
        var out: [String] = []
        var inFence = false
        let lines = markdown.components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                out.append(line)
                index += 1
                continue
            }
            if inFence {
                out.append(line)
                index += 1
                continue
            }
            if trimmed.hasPrefix("<!--") {
                while index < lines.count, !lines[index].contains("-->") { index += 1 }
                index += 1
                continue
            }
            if let name = rawBlockTags.first(where: { opens(trimmed, $0) }) {
                var block: [String] = []
                let closing = "</\(name)>"
                // SVG and <details> may hold blank lines: they run to their closing tag.
                let toClosingTag = (name == "svg" || name == "details") && lines[index...].contains { $0.contains(closing) }
                while index < lines.count {
                    let current = lines[index]
                    if !toClosingTag, current.trimmingCharacters(in: .whitespaces).isEmpty { break }
                    block.append(current)
                    index += 1
                    if toClosingTag, current.contains(closing) { break }
                }
                out.append("")
                out.append(rawToken(raw.count))
                out.append("")
                raw.append(block.joined(separator: "\n"))
                continue
            }
            out.append(line)
            index += 1
        }
        return out.joined(separator: "\n")
    }

    private static func opens(_ line: String, _ name: String) -> Bool {
        let lower = line.lowercased()
        guard lower.hasPrefix("<\(name)") else { return false }
        let next = lower.dropFirst(name.count + 1).first
        return next == nil || next == ">" || next == " " || next == "/"
    }

    /// Gives every heading the id the docs link to: `DocsText.headingID` of its text, inline code
    /// included, which is also what `KnowledgeDocument.headings` records for `check()`.
    static func withHeadingIDs(_ html: String) -> String {
        let ns = html as NSString
        var result = ""
        var cursor = 0
        var used: Set<String> = []
        for match in heading.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let level = ns.substring(with: match.range(at: 1))
            let inner = ns.substring(with: match.range(at: 2))
            let text = unescape(tag.stringByReplacingMatches(in: inner, range: NSRange(location: 0, length: (inner as NSString).length), withTemplate: ""))
            let id = DocsText.headingID(text)
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            // The first heading with an id keeps it, as a browser would resolve the anchor.
            if id.isEmpty || !used.insert(id).inserted {
                result += ns.substring(with: match.range)
            } else {
                result += "<h\(level) id=\"\(escape(id))\">\(inner)</h\(level)>"
            }
            cursor = match.range.location + match.range.length
        }
        return result + ns.substring(from: cursor)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Only purpose tokens (the project's, else the bundled defaults), so the page follows `data-theme`.
    private static let style = """
    * { box-sizing: border-box; }
    html { background: var(--color-surface); }
    body { margin: 0; background: var(--color-surface); color: var(--color-foreground); font: 14px/1.6 ui-sans-serif, system-ui, -apple-system, sans-serif; -webkit-text-size-adjust: 100%; }
    .md { padding: 20px 28px 64px; overflow-wrap: anywhere; }
    .md h1, .md h2, .md h3, .md h4 { line-height: 1.25; margin: 1.5em 0 0.5em; scroll-margin-top: 12px; }
    .md h1 { font-size: 22px; margin-top: 0.2em; }
    .md h2 { font-size: 17px; padding-bottom: 6px; border-bottom: 1px solid var(--color-border); }
    .md h3 { font-size: 15px; }
    .md h4 { font-size: 14px; }
    .md p { margin: 0.7em 0; }
    .md a { color: var(--color-primary-ink, var(--color-primary)); text-decoration: none; }
    .md a:hover { text-decoration: underline; }
    .md code { font-family: ui-monospace, "SF Mono", Menlo, monospace; font-size: 12.5px; background: var(--color-surface-muted); border-radius: 4px; padding: 1px 5px; }
    .md pre { background: var(--color-surface-muted); border: 1px solid var(--color-border); border-radius: 8px; padding: 12px 14px; overflow-x: auto; }
    .md pre code { background: none; padding: 0; }
    .md ul, .md ol { padding-left: 1.5em; }
    .md li { margin: 0.2em 0; }
    .md li.task { list-style: none; margin-left: -1.3em; }
    .md li.task input { margin-right: 0.4em; }
    .md blockquote { margin: 0.8em 0; padding: 0.1em 1em; border-left: 3px solid var(--color-border); color: var(--color-foreground-muted); }
    .md hr { border: 0; border-top: 1px solid var(--color-border); margin: 1.6em 0; }
    .md table { border-collapse: collapse; width: 100%; margin: 1em 0; font-size: 13px; display: block; overflow-x: auto; }
    .md th { text-align: left; font-weight: 600; font-size: 12px; color: var(--color-foreground-muted); white-space: nowrap; }
    .md th, .md td { padding: 7px 10px; border-bottom: 1px solid var(--color-border); vertical-align: top; overflow-wrap: break-word; }
    .md img, .md svg, .md video { max-width: 100%; height: auto; }
    .md img { border: 1px solid var(--color-border); border-radius: 8px; }
    .md .muted, .muted { color: var(--color-foreground-muted); }
    .md :target { background: var(--color-primary-subtle); border-radius: 4px; }
    """
}
