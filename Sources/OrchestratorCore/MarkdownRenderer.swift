import Foundation
import OrchestratorShared

/// Minimal Markdown → HTML renderer for the PRD viewer and other in-app
/// markdown surfaces (subagent / slash-command preview).
///
/// Lives in Core so any app target can share the same renderer.
/// Supports: ATX headings, paragraphs,
/// fenced code blocks, inline code, bold/italic, links, bullet/numbered
/// lists (nested by indent; an ordered list keeps its first number; blank
/// lines between items keep one list), images (`![alt](src)`, `src` as
/// written: the page's base resolves it), blockquotes, horizontal rules,
/// pipe tables, and checkbox task-list items.
public enum MarkdownRenderer {
    public static func render(_ markdown: String) -> String {
        wrap(renderBody(markdown))
    }

    /// The body HTML alone. With `sourceLines`, every top-level block and
    /// list item carries `data-line="<1-based source line>"`, which the file
    /// viewer's side-by-side preview scrolls by.
    public static func renderBody(_ markdown: String, sourceLines: Bool = false) -> String {
        var lines = markdown.components(separatedBy: "\n")
        // Normalize weird dashes the skill uses as bullet markers ("—").
        lines = lines.map { line -> String in
            var l = line
            if let range = l.range(of: "^\\s*[—]\\s", options: .regularExpression) {
                l.replaceSubrange(range, with: "- ")
            }
            return l
        }

        var html = ""
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let at = sourceLines ? " data-line=\"\(i + 1)\"" : ""

            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3))
                i += 1
                var codeLines: [String] = []
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                i += 1
                let code = codeLines.joined(separator: "\n")
                html += "<pre\(at)><code class=\"lang-\(escapeHTML(lang))\">\(escapeHTML(code))</code></pre>\n"
                continue
            }

            if trimmed.isEmpty {
                i += 1
                continue
            }

            if let h = renderHeading(trimmed, attributes: at) {
                html += h + "\n"
                i += 1
                continue
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                html += "<hr\(at)/>\n"
                i += 1
                continue
            }

            if trimmed.hasPrefix("> ") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix("> ") { quoteLines.append(String(t.dropFirst(2))); i += 1 }
                    else if t.isEmpty { break }
                    else { break }
                }
                html += "<blockquote\(at)>" + renderInline(quoteLines.joined(separator: " ")) + "</blockquote>\n"
                continue
            }

            if isTableHeader(line: lines, at: i) {
                let (tableHTML, consumed) = renderTable(lines: lines, start: i, attributes: at)
                html += tableHTML
                i += consumed
                continue
            }

            if listMarker(line) != nil {
                let (listHTML, consumed) = renderList(lines: lines, start: i, sourceLines: sourceLines, lazy: true)
                html += listHTML
                i += consumed
                continue
            }

            // Paragraph: gather consecutive non-empty, non-special lines.
            var paragraphLines: [String] = [line]
            i += 1
            while i < lines.count {
                let t = lines[i].trimmingCharacters(in: .whitespaces)
                if t.isEmpty { break }
                if renderHeading(t) != nil { break }
                if t.hasPrefix("```") { break }
                if isBulletLine(t) || isNumberedLine(t) { break }
                if isTableHeader(line: lines, at: i) { break }
                if t.hasPrefix("> ") { break }
                paragraphLines.append(lines[i])
                i += 1
            }
            html += "<p\(at)>" + renderInline(paragraphLines.joined(separator: " ")) + "</p>\n"
        }

        return html
    }

    // MARK: - Block helpers

    private static func renderHeading(_ trimmed: String, attributes: String = "") -> String? {
        for level in stride(from: 6, through: 1, by: -1) {
            let prefix = String(repeating: "#", count: level) + " "
            if trimmed.hasPrefix(prefix) {
                let text = String(trimmed.dropFirst(prefix.count))
                return "<h\(level)\(attributes)>\(renderInline(text))</h\(level)>"
            }
        }
        return nil
    }

    private static func isBulletLine(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ")
    }

    private static func stripBullet(_ trimmed: String) -> String {
        String(trimmed.dropFirst(2))
    }

    private static func parseTaskItem(_ item: String) -> (Bool, String)? {
        let t = item.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[ ] ") { return (false, String(t.dropFirst(4))) }
        if t.hasPrefix("[x] ") || t.hasPrefix("[X] ") { return (true, String(t.dropFirst(4))) }
        return nil
    }

    private static func isNumberedLine(_ trimmed: String) -> Bool {
        guard let dot = trimmed.firstIndex(of: ".") else { return false }
        let prefix = trimmed[..<dot]
        guard !prefix.isEmpty, prefix.allSatisfy({ $0.isNumber }) else { return false }
        let after = trimmed.index(after: dot)
        return after < trimmed.endIndex && trimmed[after] == " "
    }

    private static func stripNumber(_ trimmed: String) -> String {
        if let dot = trimmed.firstIndex(of: ".") {
            let after = trimmed.index(after: dot)
            if after < trimmed.endIndex, trimmed[after] == " " {
                return String(trimmed[trimmed.index(after: after)...])
            }
        }
        return trimmed
    }

    // MARK: - Lists

    private struct ListMarker {
        let indent: Int
        let ordered: Bool
        let number: Int
        let text: String
    }

    /// `- item`, `* item`, `+ item` or `12. item`, after any indent (a tab counts as four spaces).
    private static func listMarker(_ line: String) -> ListMarker? {
        var indent = 0
        var rest = Substring(line)
        while let c = rest.first, c == " " || c == "\t" {
            indent += c == "\t" ? 4 : 1
            rest = rest.dropFirst()
        }
        let trimmed = String(rest).trimmingCharacters(in: .whitespaces)
        if isBulletLine(trimmed) {
            return ListMarker(indent: indent, ordered: false, number: 0, text: stripBullet(trimmed))
        }
        if isNumberedLine(trimmed), let dot = trimmed.firstIndex(of: ".") {
            return ListMarker(indent: indent, ordered: true, number: Int(trimmed[..<dot]) ?? 1, text: stripNumber(trimmed))
        }
        return nil
    }

    private static func indentation(_ line: String) -> Int {
        var n = 0
        for c in line {
            if c == " " { n += 1 } else if c == "\t" { n += 4 } else { break }
        }
        return n
    }

    /// A line that starts a block of its own, ending a list item's text.
    private static func startsBlock(_ lines: [String], at index: Int) -> Bool {
        let t = lines[index].trimmingCharacters(in: .whitespaces)
        return renderHeading(t) != nil || t.hasPrefix("```") || t.hasPrefix("> ") || isTableHeader(line: lines, at: index)
            || t == "---" || t == "***" || t == "___"
    }

    /// One list from `start`: its items at the first item's indent (one space either way is the
    /// same level), deeper items as nested lists, blank lines between items of the same kind
    /// kept in the list (a loose list), an ordered list starting at its first number. `lazy`
    /// lets an unindented line continue the item above it (only the outermost list).
    private static func renderList(lines: [String], start: Int, sourceLines: Bool, lazy: Bool) -> (String, Int) {
        guard let first = listMarker(lines[start]) else { return ("", 1) }
        let base = first.indent
        func sameLevel(_ m: ListMarker) -> Bool { m.indent <= base + 1 && m.indent + 1 >= base }
        var items: [(line: Int, text: String, children: String)] = []
        var i = start
        outer: while i < lines.count {
            guard let marker = listMarker(lines[i]), sameLevel(marker), marker.ordered == first.ordered else { break }
            var item = (line: i, text: marker.text, children: "")
            i += 1
            while i < lines.count {
                let line = lines[i]
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    var next = i
                    while next < lines.count, lines[next].trimmingCharacters(in: .whitespaces).isEmpty { next += 1 }
                    guard next < lines.count else { items.append(item); i = next; break outer }
                    if let m = listMarker(lines[next]) {
                        if sameLevel(m), m.ordered == first.ordered { items.append(item); i = next; continue outer }
                        if m.indent > base + 1 { i = next; continue }
                    }
                    items.append(item)
                    break outer
                }
                if let m = listMarker(line) {
                    if m.indent > base + 1 {
                        let (nested, consumed) = renderList(lines: lines, start: i, sourceLines: sourceLines, lazy: false)
                        item.children += nested
                        i += consumed
                        continue
                    }
                    break
                }
                guard indentation(line) > base || (lazy && item.children.isEmpty), !startsBlock(lines, at: i) else {
                    items.append(item)
                    break outer
                }
                item.text += " " + line.trimmingCharacters(in: .whitespaces)
                i += 1
            }
            items.append(item)
        }
        let tag = first.ordered ? "ol" : "ul"
        let startAttribute = first.ordered && first.number != 1 ? " start=\"\(first.number)\"" : ""
        var html = "<\(tag)\(startAttribute)>\n"
        for item in items {
            let at = sourceLines ? " data-line=\"\(item.line + 1)\"" : ""
            let children = item.children.isEmpty ? "" : "\n" + item.children
            if !first.ordered, let (checked, rest) = parseTaskItem(item.text) {
                html += "  <li class=\"task\"\(at)><input type=\"checkbox\" disabled \(checked ? "checked" : "")/> \(renderInline(rest))\(children)</li>\n"
            } else {
                html += "  <li\(at)>\(renderInline(item.text))\(children)</li>\n"
            }
        }
        html += "</\(tag)>\n"
        return (html, max(1, i - start))
    }

    private static func isTableHeader(line lines: [String], at index: Int) -> Bool {
        guard index + 1 < lines.count else { return false }
        let header = lines[index].trimmingCharacters(in: .whitespaces)
        let separator = lines[index + 1].trimmingCharacters(in: .whitespaces)
        guard header.contains("|"), separator.contains("|") else { return false }
        let cleaned = separator.replacingOccurrences(of: " ", with: "")
        return cleaned.allSatisfy { "|:-".contains($0) } && cleaned.contains("-")
    }

    private static func renderTable(lines: [String], start: Int, attributes: String) -> (String, Int) {
        let header = parsePipeRow(lines[start])
        var body: [[String]] = []
        var i = start + 2
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.isEmpty || !line.contains("|") { break }
            body.append(parsePipeRow(lines[i]))
            i += 1
        }
        var html = "<table\(attributes)>\n<thead><tr>"
        for cell in header { html += "<th>\(renderInline(cell))</th>" }
        html += "</tr></thead>\n<tbody>\n"
        for row in body {
            html += "<tr>"
            for cell in row { html += "<td>\(renderInline(cell))</td>" }
            html += "</tr>\n"
        }
        html += "</tbody></table>\n"
        return (html, i - start)
    }

    private static func parsePipeRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: - Inline

    private static func renderInline(_ text: String) -> String {
        var out = escapeHTML(text)
        out = replaceRegex(in: out, pattern: "`([^`]+)`") { match in
            "<code>\(match[1])</code>"
        }
        // Images first, set aside until the end so emphasis and links never reach into their
        // alt text or address. A destination with spaces is written in angle brackets
        // (`![x](</a b/c.png>)`), already escaped here. Inside backticks they stay text.
        var images: [String] = []
        out = outsideCode(out) { text in
            replaceRegex(in: text, pattern: #"!\[([^\]]*)\]\(\s*(&lt;.*?&gt;|[^)\s]+)(?:\s+"[^"]*")?\s*\)"#) { match in
                var src = match[2]
                if src.hasPrefix("&lt;"), src.hasSuffix("&gt;") { src = String(src.dropFirst(4).dropLast(4)) }
                images.append("<img src=\"\(attribute(src))\" alt=\"\(attribute(match[1]))\" loading=\"lazy\">")
                return imageToken(images.count - 1)
            }
        }
        out = replaceRegex(in: out, pattern: "\\*\\*([^*]+)\\*\\*") { match in
            "<strong>\(match[1])</strong>"
        }
        out = replaceRegex(in: out, pattern: "(^|[^*])\\*([^*]+)\\*") { match in
            "\(match[1])<em>\(match[2])</em>"
        }
        out = outsideCode(out) { text in
            replaceRegex(in: text, pattern: "\\[([^\\]]+)\\]\\(([^)]+)\\)") { match in
                "<a href=\"\(match[2])\">\(match[1])</a>"
            }
        }
        out = autolink(out)
        for (index, image) in images.enumerated() {
            out = out.replacingOccurrences(of: imageToken(index), with: image)
        }
        return out
    }

    private static func imageToken(_ index: Int) -> String { "\u{E000}\(index)\u{E001}" }

    /// `"` made safe inside an attribute of text that is already escaped.
    private static func attribute(_ escaped: String) -> String {
        escaped.replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// `transform` applied to the HTML outside `<code>…</code>`, so an image or a link written
    /// inside backticks stays text.
    private static func outsideCode(_ html: String, _ transform: (String) -> String) -> String {
        guard html.contains("<code>") else { return transform(html) }
        guard let code = try? NSRegularExpression(pattern: "<code>.*?</code>") else { return transform(html) }
        let ns = html as NSString
        var out = ""
        var cursor = 0
        for match in code.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += transform(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            out += ns.substring(with: match.range)
            cursor = NSMaxRange(match.range)
        }
        return out + transform(ns.substring(from: cursor))
    }

    /// Bare web addresses (`https://…`, `www.…`, `mailto:…`) become links,
    /// outside tags, code and existing links. The text is already escaped,
    /// so an `&amp;` in the address is right as it stands in `href`.
    static func autolink(_ html: String) -> String {
        guard html.contains("://") || html.contains("www.") || html.contains("mailto:") else { return html }
        guard let skip = try? NSRegularExpression(pattern: "<a\\b[^>]*>.*?</a>|<code>.*?</code>|<[^>]+>") else { return html }
        let ns = html as NSString
        var out = ""
        var cursor = 0
        func link(_ text: String) -> String {
            var result = ""
            var at = 0
            let segment = text as NSString
            for found in LinkDetector.links(in: text) {
                let written = segment.substring(with: found.range)
                let href = written.lowercased().hasPrefix("www.") ? "https://" + written : written
                result += segment.substring(with: NSRange(location: at, length: found.range.location - at))
                result += "<a href=\"\(href.replacingOccurrences(of: "\"", with: "%22"))\">\(written)</a>"
                at = NSMaxRange(found.range)
            }
            return result + segment.substring(from: at)
        }
        for match in skip.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += link(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            out += ns.substring(with: match.range)
            cursor = NSMaxRange(match.range)
        }
        return out + link(ns.substring(from: cursor))
    }

    private static func replaceRegex(in text: String, pattern: String, transform: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var result = ""
        var cursor = 0
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for m in matches {
            result += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            var groups: [String] = []
            for i in 0..<m.numberOfRanges {
                let r = m.range(at: i)
                if r.location == NSNotFound { groups.append("") } else { groups.append(ns.substring(with: r)) }
            }
            result += transform(groups)
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            result += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return result
    }

    private static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: - HTML wrap

    private static func wrap(_ body: String) -> String {
        page(body: body)
    }

    /// A whole page around `body`, in the app's style (One Dark in dark appearance, One Light
    /// in light, as the code editor), with optional extra CSS and a script at the end.
    public static func page(body: String, script: String = "", style: String = "") -> String {
        """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8"/>
        <style>
        :root {
          color-scheme: dark;
          --fg: #dcdfe6;
          --muted: #8b95a7;
          --bg: #282c34;
          --code-bg: #1e2128;
          --accent: #7fbfff;
          --border: #3b4352;
        }
        @media (prefers-color-scheme: light) {
          :root {
            color-scheme: light;
            --fg: #383a42;
            --muted: #696c77;
            --bg: #fafafa;
            --code-bg: #eef0f3;
            --accent: #2f6fd6;
            --border: #d6d9de;
          }
        }
        html, body { background: var(--bg); color: var(--fg); }
        body { font-family: -apple-system, BlinkMacSystemFont, 'Helvetica Neue', sans-serif; font-size: 14px; line-height: 1.55; margin: 0; padding: 18px 24px; }
        h1,h2,h3,h4 { line-height: 1.25; margin: 1.2em 0 0.4em; }
        h1 { font-size: 1.65em; border-bottom: 1px solid var(--border); padding-bottom: 0.3em; }
        h2 { font-size: 1.3em; border-bottom: 1px solid var(--border); padding-bottom: 0.2em; }
        h3 { font-size: 1.1em; }
        p { margin: 0.6em 0; }
        code { background: var(--code-bg); padding: 2px 5px; border-radius: 3px; font-family: 'SF Mono', Menlo, monospace; font-size: 0.92em; }
        pre { background: var(--code-bg); padding: 10px 14px; border-radius: 6px; overflow-x: auto; }
        pre code { background: transparent; padding: 0; }
        a { color: var(--accent); }
        ul, ol { padding-left: 1.6em; }
        li { margin: 0.15em 0; }
        li.task { list-style: none; margin-left: -1.4em; }
        li.task input { margin-right: 0.4em; }
        blockquote { margin: 0.6em 0; padding: 0.2em 0.9em; border-left: 3px solid var(--border); color: var(--muted); }
        hr { border: 0; border-top: 1px solid var(--border); margin: 1.4em 0; }
        table { border-collapse: collapse; margin: 0.8em 0; width: 100%; }
        th, td { border: 1px solid var(--border); padding: 6px 10px; text-align: left; }
        th { background: var(--code-bg); }
        img { max-width: 100%; height: auto; }
        \(style)
        </style>
        </head>
        <body>
        \(body)
        \(script.isEmpty ? "" : "<script>\(script)</script>")
        </body>
        </html>
        """
    }
}
