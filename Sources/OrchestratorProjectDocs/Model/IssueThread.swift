import Foundation

/// One message of a thread:
/// `**<who>** (<worker | supervisor | user>) · <YYYY-MM-DD HH:MM> · <optional tag>`, then its paragraphs.
public struct IssueMessage: Sendable, Equatable {
    public let author: String
    /// `worker`, `supervisor`, `user`; empty when the header names none.
    public let role: String
    /// `YYYY-MM-DD HH:MM` (or the date alone), as written.
    public let date: String
    /// What follows the date: "Review finding", "Note · manager · from site-assistant D26"; may be empty.
    public let tag: String
    /// The message's Markdown, without its header line.
    public let body: String
}

/// One `## <id>: <title>` block of a `resolved-issues.md`: the tracker's, or a feature's.
public struct IssueThread: Sendable, Equatable, Identifiable {
    /// The part before the colon, lower case; a heading without one gives the slug of its text.
    public let id: String
    public let title: String
    /// `**Task** T3`: the task or row the thread belongs to; may be empty.
    public let task: String
    /// `**Status** Open`, `Resolved`, `In review`…; may be empty.
    public let status: String
    /// The whole block as Markdown, heading included: what a thread view renders.
    public let markdown: String
    /// The block's Markdown below the heading and the Task/Status line, up to the first message.
    public let preamble: String
    /// The messages, oldest first as written.
    public let messages: [IssueMessage]

    /// Settled: the status starts with "Resolved" or "Closed".
    public var isResolved: Bool {
        let lower = status.lowercased()
        return lower.hasPrefix("resolved") || lower.hasPrefix("closed")
    }

    // MARK: Parsing

    private static let fence = Rx(#"^\s*(```|~~~)"#)
    private static let heading = Rx(#"^##\s+(.+?)\s*$"#)
    private static let idTitle = Rx(#"^([A-Za-z0-9-]+):\s+(.*)$"#)
    private static let taskStatus = Rx(#"^\*\*Task\*\*\s*(.*?)\s*·\s*\*\*Status\*\*\s*(.*?)\s*$"#)
    private static let statusOnly = Rx(#"^\*\*Status\*\*:?\s*(.*?)\s*$"#)
    private static let messageHead = Rx(#"^\*\*([^*]+)\*\*(?:\s*\(([^)]*)\))?\s*·\s*(\d{4}-\d{2}-\d{2}(?: \d{2}:\d{2})?)(?:\s*·\s*(.*?))?\s*$"#)

    /// The threads of a `resolved-issues.md`, in file order. `## ` lines inside code blocks and
    /// HTML comments (the template's example block) don't start a thread.
    public static func parse(_ markdown: String) -> [IssueThread] {
        var blocks: [[String]] = []
        var current: [String]?
        var fenceMark: String?
        var inComment = false
        for line in DocsText.lines(markdown) {
            let wasInside = fenceMark != nil || inComment
            if let mark = fenceMark {
                if DocsText.trim(line).hasPrefix(mark) { fenceMark = nil }
            } else if inComment {
                if line.contains("-->") { inComment = false }
            } else if let mark = fence.first(line)?[1] {
                fenceMark = mark
            } else if let open = line.range(of: "<!--"), line.range(of: "-->", range: open.upperBound..<line.endIndex) == nil {
                inComment = true
            }
            if !wasInside, fenceMark == nil, !inComment, line.hasPrefix("## ") {
                if let current { blocks.append(current) }
                current = [line]
            } else {
                current?.append(line)
            }
        }
        if let current { blocks.append(current) }
        return blocks.map(thread)
    }

    /// One thread of a `resolved-issues.md` by id (any case); nil when there is none.
    public static func find(id: String, in markdown: String) -> IssueThread? {
        let wanted = id.lowercased()
        return parse(markdown).first { $0.id == wanted }
    }

    /// The threads of a `resolved-issues.md` file; a missing file has none.
    public static func load(_ file: URL) -> [IssueThread] {
        DocsText.read(file).map(parse) ?? []
    }

    private static func thread(_ lines: [String]) -> IssueThread {
        let text = heading.first(lines[0])?[1] ?? ""
        var title = DocsText.plain(text)
        if let split = idTitle.first(title) { title = split[2] ?? title }
        var task = "", status = ""
        var preamble: [String] = []
        var messages: [(head: Rx.Match, body: [String])] = []
        for line in lines.dropFirst() {
            if let head = messageHead.first(line) {
                messages.append((head, []))
            } else if !messages.isEmpty {
                messages[messages.count - 1].body.append(line)
            } else if task.isEmpty, status.isEmpty, let match = taskStatus.first(line) {
                task = match[1] ?? ""
                status = match[2] ?? ""
            } else if status.isEmpty, let match = statusOnly.first(line) {
                status = match[1] ?? ""
            } else {
                preamble.append(line)
            }
        }
        return IssueThread(
            id: DocsText.headingID(text), title: title, task: task, status: status,
            markdown: DocsText.trim(lines.joined(separator: "\n")),
            preamble: DocsText.trim(preamble.joined(separator: "\n")),
            messages: messages.map { message in
                IssueMessage(
                    author: DocsText.trim(message.head[1] ?? ""), role: DocsText.trim(message.head[2] ?? ""),
                    date: message.head[3] ?? "", tag: message.head[4] ?? "",
                    body: DocsText.trim(message.body.joined(separator: "\n"))
                )
            }
        )
    }
}

extension FeatureCatalog {
    /// The threads of a feature's `resolved-issues.md`, in file order. Throws when the feature has no folder.
    public func threads(of id: String) throws -> [IssueThread] {
        IssueThread.load(try existingFolder(of: id).appendingPathComponent("resolved-issues.md"))
    }
}
