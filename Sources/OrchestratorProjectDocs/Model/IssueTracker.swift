import Foundation

/// One row of the tracker's table:
/// `| State | **<id>** · <title> (<Severity>, <area>) | Worker | Needs | Done when | Tags |`.
public struct IssueRow: Sendable, Equatable, Identifiable {
    /// The bold id in the Task cell: kebab-case, stable.
    public let id: String
    public let title: String
    /// `Major`, `Minor`, `Question`, `Note`; empty when the Task cell names none.
    public let severity: String
    /// What follows the severity in the brackets: "CMS, public page rendering (Lists)".
    public let area: String
    /// `To do`, `In progress`, `In review`, `Done`, `Blocked`.
    public let state: String
    public let worker: String
    /// Where the finding came from.
    public let needs: String
    public let doneWhen: String
    /// The Tags cell: lower case, in order, without repeats. Empty when the table has no Tags column.
    public let tags: [String]
}

/// The tracker's rows and counts, read in one go.
public struct IssueSnapshot: Sendable, Equatable {
    /// `tasks.md`: the open issues.
    public let open: [IssueRow]
    /// `tasks-archive.md`: the closed ones.
    public let archive: [IssueRow]

    /// Open rows of one severity (`Major`, `Minor`, `Question`, `Note`).
    public func openCount(severity: String) -> Int {
        open.filter { $0.severity == severity }.count
    }
}

/// The Issues tracker: open findings no feature owns, in `<docs>/issues/`.
///
///     tasks.md            the open issues: one Markdown table, a row per issue
///     tasks-archive.md    the closed issues, the same table
///     resolved-issues.md  one `## <id>: <title>` thread per issue, open and closed
public struct IssueTracker: Sendable {
    public static let openFile = "tasks.md"
    public static let archiveFile = "tasks-archive.md"
    public static let threadsFile = "resolved-issues.md"
    public static let severities = ["Major", "Minor", "Question", "Note"]

    public let docs: URL
    public var folder: URL { docs.appendingPathComponent("issues", isDirectory: true) }

    public init(docs: URL) {
        self.docs = docs
    }

    // MARK: Read

    /// Open and archived rows. A missing file is an empty table.
    public func read() -> IssueSnapshot {
        IssueSnapshot(open: rows(in: Self.openFile), archive: rows(in: Self.archiveFile))
    }

    /// The open rows (or the archive's) that pass the tag filter and the text query, in table order.
    public func rows(archive: Bool = false, tags: [String] = [], query: String = "") -> [IssueRow] {
        Self.filter(rows(in: archive ? Self.archiveFile : Self.openFile), tags: tags, query: query)
    }

    /// The tags in use on the open rows (or the archive's), grouped.
    public func tagGroups(archive: Bool = false) -> [IssueTagGroup] {
        IssueTags.groups(in: rows(in: archive ? Self.archiveFile : Self.openFile))
    }

    /// Every thread of `issues/resolved-issues.md`, in file order.
    public func threads() -> [IssueThread] {
        IssueThread.load(folder.appendingPathComponent(Self.threadsFile))
    }

    /// One row's thread; nil when `resolved-issues.md` has none with this id.
    public func thread(id: String) -> IssueThread? {
        let wanted = id.lowercased()
        return threads().first { $0.id == wanted }
    }

    private func rows(in file: String) -> [IssueRow] {
        Self.parseTable(DocsText.read(folder.appendingPathComponent(file)) ?? "")
    }

    // MARK: Filter

    /// Rows that pass `tags` (OR within a tag group, AND across groups) and `query` (every word
    /// in the id, title or area, any case). Empty filters pass everything.
    public static func filter(_ rows: [IssueRow], tags: [String] = [], query: String = "") -> [IssueRow] {
        let filter = tags.map { DocsText.trim($0).lowercased() }.filter { !$0.isEmpty }
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return rows.filter { row in
            guard IssueTags.matches(tags: row.tags, filter: filter) else { return false }
            if words.isEmpty { return true }
            let hay = "\(row.id) \(row.title) \(row.area)".lowercased()
            return words.allSatisfy(hay.contains)
        }
    }

    // MARK: Table

    private static let rowStart = Rx(#"^\s*\|"#)
    private static let separator = Rx(#"^\s*\|[\s:|-]+\|\s*$"#)
    private static let edgePipes = Rx(#"^\||\|$"#)
    private static let unescapedPipe = Rx(#"(?<!\\)\|"#)
    private static let boldID = Rx(#"\*\*([^*]+)\*\*"#)
    private static let idPart = Rx(#"\*\*[^*]+\*\*\s*·?\s*"#)
    private static let severityOpen = Rx(#"\((Major|Minor|Question|Note)\b(?:,\s*)?"#)
    private static let closing = Rx(#"\)\s*$"#)

    // Splits a table row on its unescaped pipes; `\|` stays in the cell as `|`.
    private static func cells(_ line: String) -> [String] {
        unescapedPipe.split(edgePipes.replace(DocsText.trim(line), with: ""))
            .map { DocsText.trim($0).replacingOccurrences(of: "\\|", with: "|") }
    }

    /// The rows of the first table in `markdown` whose header has a "Task" column. A row
    /// without a bold id is skipped.
    public static func parseTable(_ markdown: String) -> [IssueRow] {
        let lines = DocsText.lines(markdown)
        var i = 0
        while i + 1 < lines.count {
            defer { i += 1 }
            guard rowStart.test(lines[i]), separator.test(lines[i + 1]) else { continue }
            let head = cells(lines[i]).map { $0.lowercased() }
            guard head.contains("task") else { continue }
            var rows: [IssueRow] = []
            var j = i + 2
            while j < lines.count, rowStart.test(lines[j]) {
                defer { j += 1 }
                let row = cells(lines[j])
                let get = { (name: String) -> String in
                    guard let column = head.firstIndex(of: name), column < row.count else { return "" }
                    return row[column]
                }
                let task = get("task")
                guard let id = boldID.first(task)?[1].map(DocsText.trim), !id.isEmpty else { continue }
                let rest = idPart.replaceFirst(task, with: "")
                // "(Major, CMS, public page rendering (Lists))": the last "(<Severity>" opens it.
                let source = rest as NSString
                var title = DocsText.trim(rest), severity = "", area = ""
                if let open = severityOpen.all(rest).last, closing.test(rest) {
                    severity = open[1] ?? ""
                    title = DocsText.trim(source.substring(to: open.range.location))
                    area = DocsText.trim(closing.replace(source.substring(from: open.range.location + open.range.length), with: ""))
                }
                rows.append(IssueRow(
                    id: id, title: title, severity: severity, area: area, state: get("state"), worker: get("worker"),
                    needs: get("needs"), doneWhen: get("done when"), tags: IssueTags.parse(cell: get("tags"))
                ))
            }
            return rows
        }
        return []
    }
}
