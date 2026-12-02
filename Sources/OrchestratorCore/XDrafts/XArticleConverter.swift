import Foundation

/// An image the markdown places with `![alt](path)` on its own line. The
/// body gets an `[IMAGE: name]` marker paragraph where it goes; the
/// extension uploads the file there and removes the marker.
public struct XArticleImageRef: Equatable, Sendable {
    /// The file's stem as md2draft read it (`[\w-]+` before the extension).
    public var name: String
    public var alt: String
    /// The path as written in the markdown.
    public var path: String
    /// 1-based line in the source file.
    public var line: Int
}

public struct XArticleConversion: Equatable, Sendable {
    /// The `# ` H1, nil when the markdown has none.
    public var title: String?
    public var content: XArticleContent
    public var images: [XArticleImageRef]
    /// Saved anyway; something reads differently than the markdown suggests.
    public var warnings: [String]
    /// The draft is refused: the editor would show broken text.
    public var errors: [String]
}

/// Markdown → the X Article editor's content. A faithful port of
/// autocraft's `md2draft.py` (golden-tested against its output), plus the
/// checks md2draft left to the reader: everything the editor can't
/// represent is reported as a warning (lossy but readable) or an error
/// (would publish broken text). The dialect is `XArticleFormatSpec.text`.
public enum XArticleConverter {
    public static let markerPrefix = "[IMAGE: "

    public static func marker(_ name: String) -> String { "\(markerPrefix)\(name)]" }

    /// The image name in an `[IMAGE: name]` marker paragraph.
    public static func markerName(_ text: String) -> String? {
        guard text.hasPrefix(markerPrefix), text.hasSuffix("]") else { return nil }
        return String(text.dropFirst(markerPrefix.count).dropLast())
    }

    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp"]

    public static func convert(_ source: String) -> XArticleConversion {
        var state = State()
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
        let beforeComment = normalized.components(separatedBy: "<!--")[0]
        let all = beforeComment.components(separatedBy: "\n")

        // Title: the first `# ` line. The `>` composer note under it (and
        // blank lines) is skipped, as md2draft does.
        var start = 0
        var title: String?
        if let h1 = all.firstIndex(where: { $0.hasPrefix("# ") }) {
            title = String(all[h1].dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            start = h1 + 1
            var skippedNote = 0
            while start < all.count, all[start].trimmed.isEmpty || all[start].hasPrefix(">") {
                if all[start].hasPrefix(">") { skippedNote += 1 }
                start += 1
            }
            if skippedNote > 0 {
                state.warn("the \(skippedNote) `>` line\(skippedNote == 1 ? "" : "s") right under the title were read as a note to the composer and left out of the body")
            }
        }
        let lines = Array(all[start...])

        var i = 0
        while i < lines.count {
            let raw = lines[i]
            let s = raw.trimmed
            let lineNo = start + i + 1

            if s.hasPrefix("```") {
                guard let m = Regex.fenceOpen.match(raw) else {
                    state.error("line \(lineNo): a code fence's language must be one word (letters, digits, _), got `\(s)`")
                    i += 1
                    continue
                }
                state.flush()
                let indent = m[1], lang = m[2]
                var code: [String] = []
                i += 1
                while i < lines.count, Regex.fenceClose.match(lines[i]) == nil {
                    let l = lines[i]
                    code.append(l.hasPrefix(indent) ? String(l.dropFirst(indent.count)) : l)
                    i += 1
                }
                if i >= lines.count {
                    state.error("line \(lineNo): code fence ``` is never closed")
                    break
                }
                state.atomic("```" + lang + "\n" + code.joined(separator: "\n") + "\n```")
                i += 1
                continue
            }
            if s.hasPrefix("|") {
                state.flush()
                var table: [String] = []
                while i < lines.count, lines[i].trimmed.hasPrefix("|") {
                    table.append(lines[i].trimmed)
                    i += 1
                }
                state.atomic(table.joined(separator: "\n"))
                continue
            }
            if s.hasPrefix("$$") {
                state.flush()
                if s.count > 4, s.hasSuffix("$$") {
                    state.atomic(s)
                    state.noteLatex()
                    i += 1
                    continue
                }
                var tex = [s]
                i += 1
                while i < lines.count, !lines[i].trimmed.hasSuffix("$$") {
                    tex.append(lines[i].trimmed)
                    i += 1
                }
                if i >= lines.count {
                    state.error("line \(lineNo): LaTeX block $$ is never closed")
                    break
                }
                tex.append(lines[i].trimmed)
                state.atomic(tex.joined(separator: "\n"))
                state.noteLatex()
                i += 1
                continue
            }

            let indented = raw.first == " " || raw.first == "\t"
            if s.isEmpty || s == ">" {
                state.flush()
            } else if s.hasPrefix("## ") {
                state.flush(); state.add("header-two", String(s.dropFirst(3)), line: lineNo)
            } else if let m = Regex.deepHeading.match(s) {
                state.flush()
                state.add("unstyled", "**" + m[2] + "**", line: lineNo)
                state.warn("line \(lineNo): `\(m[1])` subheadings become a bold paragraph (the editor's Subheading block type is unverified)")
            } else if s.hasPrefix("# ") {
                state.flush(); state.add("header-two", String(s.dropFirst(2)), line: lineNo)
                state.warn("line \(lineNo): a second `# ` heading became a `## ` heading (only the first `# ` is the title)")
            } else if s.hasPrefix("> ") {
                state.flush(); state.add("blockquote", String(s.dropFirst(2)), line: lineNo)
            } else if s.hasPrefix("![") {
                state.flush()
                state.image(s, line: lineNo)
            } else if Regex.rule.match(s) != nil {
                state.flush()
                state.warn("line \(lineNo): `\(s)` divider dropped (add one in the editor with Insert → Divider)")
            } else if let m = Regex.bullet.match(s) {
                state.flush()
                if indented { state.nested(lineNo) }
                state.add("unordered-list-item", m[1], line: lineNo)
            } else if Regex.ordered.match(s) != nil {
                state.flush()
                if indented { state.nested(lineNo) }
                state.add("ordered-list-item", Regex.ordered.replace(s, with: ""), line: lineNo)
            } else {
                state.para.append((s, lineNo))
            }
            i += 1
        }
        state.flush()

        if state.blocks.isEmpty, state.errors.isEmpty { state.error("the article body is empty") }
        state.flushNotes()
        return XArticleConversion(title: title, content: XArticleContent(blocks: state.blocks, entityMap: state.entities),
                                  images: state.images, warnings: state.warnings, errors: state.errors)
    }

    // MARK: - Builder

    private struct State {
        var blocks: [XArticleBlock] = []
        var entities: [XArticleEntity] = []
        var images: [XArticleImageRef] = []
        var warnings: [String] = []
        var errors: [String] = []
        var para: [(String, Int)] = []
        var inlineCode: [String] = []
        var nestedLines: [Int] = []
        var latex = false

        mutating func warn(_ s: String) { warnings.append(s) }
        mutating func error(_ s: String) { errors.append(s) }

        mutating func nextKey() -> String {
            // Deterministic and unique within the article; the editor
            // only needs distinct keys.
            "o" + String(blocks.count, radix: 36).leftPadded(to: 4)
        }

        mutating func add(_ type: String, _ text: String, line: Int) {
            let (t, ranges) = inline(text, line: line)
            blocks.append(XArticleBlock(key: nextKey(), type: type, text: t, inlineStyleRanges: ranges))
        }

        mutating func atomic(_ markdown: String) {
            let index = entities.count
            entities.append(XArticleEntity(key: String(index),
                                           value: XArticleEntityValue(type: "MARKDOWN", mutability: "Mutable", data: ["markdown": markdown])))
            blocks.append(XArticleBlock(key: nextKey(), type: "atomic", text: " ",
                                        entityRanges: [XArticleEntityRange(key: index, offset: 0, length: 1)]))
        }

        mutating func flush() {
            guard !para.isEmpty else { return }
            let text = para.map(\.0).joined(separator: " ")
            let line = para[0].1
            para = []
            if text.contains("![") {
                error("line \(line): an image inside a paragraph; put `![alt](path)` alone on its own line")
            }
            add("unstyled", text, line: line)
        }

        mutating func image(_ s: String, line: Int) {
            guard let m = XArticleConverter.Regex.image.match(s) else {
                error("line \(line): can't read the image `\(s)`; write `![alt](path/name.jpg)` alone on its line")
                return
            }
            let alt = m[1], path = m[2], rest = m[3].trimmed
            if !rest.isEmpty {
                error("line \(line): text after an image (`\(rest)`); an image must be alone on its line")
            }
            let ext = (path as NSString).pathExtension.lowercased()
            guard XArticleConverter.imageExtensions.contains(ext) else {
                error("line \(line): inline image `\(path)` has type .\(ext); the article converter takes jpg, jpeg, png, gif or webp")
                return
            }
            guard let nm = XArticleConverter.Regex.imageName.match(path + ")") else {
                error("line \(line): image file name `\((path as NSString).lastPathComponent)` needs letters, digits, _ or - before the extension")
                return
            }
            let name = nm[1]
            if images.contains(where: { $0.name == name }) {
                error("line \(line): two inline images are named `\(name)`; every image needs its own file name (it marks where the image goes)")
                return
            }
            images.append(XArticleImageRef(name: name, alt: alt, path: path, line: line))
            blocks.append(XArticleBlock(key: nextKey(), type: "unstyled", text: XArticleConverter.marker(name)))
        }

        mutating func nested(_ line: Int) { nestedLines.append(line) }
        mutating func noteLatex() { latex = true }

        /// md2draft's `inline()`: inline code loses its backticks, then
        /// `**bold**` becomes a `Bold` range at UTF-16 offsets. The extras
        /// (links, italic, strikethrough) are flattened with a warning.
        mutating func inline(_ raw: String, line: Int) -> (String, [XArticleStyleRange]) {
            typealias R = XArticleConverter.Regex
            for m in R.code.matches(raw) where inlineCode.count < 50 { inlineCode.append(m[1]) }
            var text = R.code.replace(raw, with: "$1")
            if R.link.match(text) != nil {
                warn("line \(line): links become plain text `text (url)` (the editor's link entity is unverified)")
                text = R.link.replace(text) { m in m[1] == m[2] ? m[2] : "\(m[1]) (\(m[2]))" }
            }
            if R.italic.match(text) != nil || R.italicUnderscore.match(text) != nil {
                warn("line \(line): *italic* is not converted; its markers were removed (editor support unverified)")
                text = R.italicUnderscore.replace(R.italic.replace(text, with: "$1"), with: "$1")
            }
            if R.strike.match(text) != nil {
                warn("line \(line): ~~strikethrough~~ is not converted; its markers were removed")
                text = R.strike.replace(text, with: "$1")
            }
            if R.html.match(text) != nil {
                warn("line \(line): inline HTML is kept as literal text")
            }
            let ns = text as NSString
            var out = ""
            var outLen = 0
            var ranges: [XArticleStyleRange] = []
            var cursor = 0
            for m in R.bold.regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let before = ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                out += before
                outLen += (before as NSString).length
                let inner = ns.substring(with: NSRange(location: m.range.location + 2, length: m.range.length - 4))
                let innerLen = (inner as NSString).length
                ranges.append(XArticleStyleRange(offset: outLen, length: innerLen, style: "Bold"))
                out += inner
                outLen += innerLen
                cursor = m.range.location + m.range.length
            }
            out += ns.substring(from: cursor)
            return (out, ranges)
        }

        mutating func flushNotes() {
            if !inlineCode.isEmpty {
                let sample = inlineCode.prefix(5).map { "`\($0)`" }.joined(separator: ", ")
                warnings.insert("inline code has no style in the editor: \(inlineCode.count) span\(inlineCode.count == 1 ? "" : "s") keep their text without backticks (\(sample)\(inlineCode.count > 5 ? ", …" : ""))", at: 0)
            }
            if !nestedLines.isEmpty {
                warn("nested list items were flattened to the top level (lines \(nestedLines.map(String.init).joined(separator: ", "))); the editor has no nesting")
            }
            if latex {
                warn("LaTeX ($$ … $$) goes in as a MARKDOWN block; that shape is unverified, so check it in Preview")
            }
        }
    }

    // MARK: - Patterns

    struct Regex {
        let regex: NSRegularExpression

        init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
            regex = try! NSRegularExpression(pattern: pattern, options: options)
        }

        /// Capture groups of the first match (0 = whole), "" for a group
        /// that didn't take part.
        func match(_ s: String) -> [String]? {
            let ns = s as NSString
            guard let m = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
            return groups(m, ns)
        }

        func matches(_ s: String) -> [[String]] {
            let ns = s as NSString
            return regex.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { groups($0, ns) }
        }

        func replace(_ s: String, with template: String) -> String {
            regex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
        }

        func replace(_ s: String, _ transform: ([String]) -> String) -> String {
            let ns = s as NSString
            var out = ""
            var cursor = 0
            for m in regex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                out += transform(groups(m, ns))
                cursor = m.range.location + m.range.length
            }
            return out + ns.substring(from: cursor)
        }

        private func groups(_ m: NSTextCheckingResult, _ ns: NSString) -> [String] {
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }

        static let fenceOpen = Regex(#"^(\s*)```(\w*)\s*$"#)
        static let fenceClose = Regex(#"^\s*```\s*$"#)
        static let deepHeading = Regex(#"^(#{3,6}) (.*)$"#)
        static let rule = Regex(#"^(?:-{3,}|\*{3,}|_{3,})$"#)
        static let bullet = Regex(#"^[-*+] (.*)$"#)
        static let ordered = Regex(#"^\d+\. "#)
        static let image = Regex(#"^!\[([^\]]*)\]\(([^)\s]+)(?:\s+"[^"]*")?\)(.*)$"#)
        static let imageName = Regex(#"([\w-]+)\.(?:jpe?g|png|gif|webp)\)"#, [.caseInsensitive])
        static let code = Regex(#"`([^`]*)`"#)
        static let bold = Regex(#"\*\*.+?\*\*"#)
        static let link = Regex(#"(?<!!)\[([^\]]+)\]\(([^)\s]+)\)"#)
        static let italic = Regex(#"(?<![*\w])\*(?![\s*])([^*]+?)(?<![\s*])\*(?![*\w])"#)
        static let italicUnderscore = Regex(#"(?<![\w_])_(?![\s_])([^_]+?)(?<![\s_])_(?![\w_])"#)
        static let strike = Regex(#"~~(.+?)~~"#)
        static let html = Regex(#"</?[a-zA-Z][^>]*>"#)
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    func leftPadded(to n: Int) -> String {
        count >= n ? self : String(repeating: "0", count: n - count) + self
    }
}
