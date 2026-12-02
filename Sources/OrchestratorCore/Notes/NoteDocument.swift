import Foundation

/// One note as the Notes tab sees it: a title plus prose paragraphs and
/// screenshots in order. On disk it is plain Markdown (`note.md` inside
/// the note's folder), so any editor, `grep` or agent can read it:
///
///     # Note — Thu 2 Oct 2026, 14:32
///
///     First paragraph.
///
///     ![Monitor 2 · DELL U2720Q · 14:32:05](screenshot-2-143205.png)
///     `/Users/me/Library/Application Support/Orchestrator/notes/2026-10-02-143200/screenshot-2-143205.png`
///
/// The backticked line under an image is the picture's absolute path,
/// written for readers outside the app. The parser skips it (the app
/// derives the path from the note's folder), so a moved notes folder never
/// shows a stale path.
public struct NoteDocument: Equatable, Sendable {
    public enum Block: Equatable, Sendable {
        case text(String)
        /// `file` is relative to the note's folder.
        case image(file: String, caption: String)
    }

    public var title: String
    public var blocks: [Block]

    public init(title: String, blocks: [Block] = []) {
        self.title = title
        self.blocks = blocks
    }

    public var imageCount: Int {
        blocks.reduce(0) { n, b in if case .image = b { return n + 1 }; return n }
    }

    /// First prose paragraph, for list previews.
    public var firstText: String? {
        for case .text(let t) in blocks where !t.isEmpty { return t }
        return nil
    }

    // MARK: - Editing

    /// Add prose. Joins the last paragraph unless `newParagraph` or the
    /// last block is a picture.
    public mutating func appendText(_ text: String, newParagraph: Bool) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if !newParagraph, case .text(let last)? = blocks.last {
            blocks[blocks.count - 1] = .text(last + " " + t)
        } else {
            blocks.append(.text(t))
        }
    }

    public mutating func appendImage(file: String, caption: String) {
        blocks.append(.image(file: file, caption: caption))
    }

    // MARK: - Markdown

    private static let imageLine = try! NSRegularExpression(pattern: #"^!\[(.*)\]\((.+)\)\s*$"#)

    public static func parse(_ markdown: String) -> NoteDocument {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var title = ""
        var blocks: [Block] = []
        var paragraph: [String] = []
        var lastImageFile: String?
        var sawContent = false

        func flush() {
            let text = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(.text(text)) }
            paragraph = []
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !sawContent, !trimmed.isEmpty {
                sawContent = true
                if trimmed.hasPrefix("# ") {
                    title = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    continue
                }
            }
            if trimmed.isEmpty {
                flush()
                continue
            }
            let ns = trimmed as NSString
            if let m = imageLine.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
                flush()
                let file = ns.substring(with: m.range(at: 2))
                blocks.append(.image(file: file.removingPercentEncoding ?? file, caption: ns.substring(with: m.range(at: 1))))
                lastImageFile = file.removingPercentEncoding ?? file
                continue
            }
            // The path echo under a picture.
            if paragraph.isEmpty, let file = lastImageFile, trimmed.hasPrefix("`"), trimmed.hasSuffix("`"),
               trimmed.dropFirst().dropLast().hasSuffix("/" + file) {
                lastImageFile = nil
                continue
            }
            lastImageFile = nil
            paragraph.append(line)
        }
        flush()
        return NoteDocument(title: title, blocks: blocks)
    }

    /// `markdown` with its `# title` line set to `title`, everything else
    /// byte-for-byte (a hand-edited note keeps its formatting). A note
    /// without a leading heading gets one.
    public static func replacingTitle(in markdown: String, with title: String) -> String {
        var lines = markdown.components(separatedBy: "\n")
        let heading = "# " + title.replacingOccurrences(of: "\n", with: " ")
        if let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           lines[first].trimmingCharacters(in: .whitespaces).hasPrefix("# ") {
            lines[first] = heading
            return lines.joined(separator: "\n")
        }
        return heading + "\n\n" + markdown
    }

    private static let imageLink = try! NSRegularExpression(pattern: #"!\[([^\]]*)\]\(([^)\s]+)\)"#)

    /// `markdown` made to work outside its folder ("Copy as Markdown"):
    /// every relative image link becomes the picture's absolute path, in
    /// `<…>` so the space in "Application Support" stays legal CommonMark.
    /// Absolute paths, URLs and everything else are left as they are.
    public static func portableMarkdown(_ markdown: String, folder: String) -> String {
        let ns = markdown as NSString
        var out = ""
        var cursor = 0
        for m in imageLink.matches(in: markdown, range: NSRange(location: 0, length: ns.length)) {
            let dest = ns.substring(with: m.range(at: 2))
            guard !dest.hasPrefix("/"), !dest.hasPrefix("<"), !dest.contains("://") else { continue }
            let file = dest.removingPercentEncoding ?? dest
            let path = (folder as NSString).appendingPathComponent(file)
                .replacingOccurrences(of: "<", with: "%3C")
                .replacingOccurrences(of: ">", with: "%3E")
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            out += "![\(ns.substring(with: m.range(at: 1)))](<\(path)>)"
            cursor = m.range.location + m.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }

    /// The note's body as the Preview renders it: the prose as written and each picture as
    /// `![caption](<file>)`, relative to the note's folder; no title (the header shows it) and
    /// no path line under a picture (the rendered figure shows the path).
    public var previewMarkdown: String {
        blocks.map { block -> String in
            switch block {
            case .text(let text):
                return text
            case .image(let file, let caption):
                let safeCaption = caption.replacingOccurrences(of: "]", with: ")").replacingOccurrences(of: "\n", with: " ")
                return "![\(safeCaption)](<\(file.replacingOccurrences(of: ">", with: "%3E"))>)"
            }
        }.joined(separator: "\n\n")
    }

    /// Markdown for `note.md`. `folder` is the note's folder, written as
    /// the absolute path under each picture.
    public func markdown(folder: String) -> String {
        var out = "# \(title)\n"
        for block in blocks {
            out += "\n"
            switch block {
            case .text(let t):
                out += t + "\n"
            case .image(let file, let caption):
                let safeCaption = caption.replacingOccurrences(of: "]", with: ")").replacingOccurrences(of: "\n", with: " ")
                let link = file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file
                out += "![\(safeCaption)](\(link))\n"
                out += "`\((folder as NSString).appendingPathComponent(file))`\n"
            }
        }
        return out
    }
}
