import Foundation
import OrchestratorProjectDocs

/// How much room the page has: which columns a table keeps and how the header is laid out.
enum KnowledgeAnalyticsFit: Equatable, Sendable {
    /// Every column.
    case wide
    /// The secondary columns go.
    case narrow
    /// The pane a 900pt window leaves beside the side list: the essentials only.
    case compact

    /// `scale` is the app's text scale: the columns' widths grow with the text, so bigger text
    /// needs a wider page for the same columns.
    init(width: CGFloat, scale: CGFloat = 1) {
        let width = width / max(scale, 0.1)
        self = width >= 760 ? .wide : (width >= 470 ? .narrow : .compact)
    }
}

/// The columns of the three tables. The raw value is what `KnowledgeAnalyticsSort.column` holds.
enum KnowledgeAnalyticsColumn: String, Sendable {
    case document, documentOpens, documentAgents, documentWritten, documentLast
    case search, asked, results, openedAfter, searchLast
    case agent, agentSearches, agentOpens, agentWritten, codeEdits, readFirst, agentNudges, lastActive
    case nudgeWhen, nudgeAgent, nudgeTrigger, nudgeAsked, nudgeReadAfter

    var title: String {
        switch self {
        case .document: return "Document"
        case .documentOpens, .agentOpens: return "Opens"
        case .documentAgents: return "Agents"
        case .documentWritten, .agentWritten: return "Written"
        case .documentLast: return "Last opened"
        case .search: return "Search"
        case .asked: return "Asked"
        case .results: return "Results"
        case .openedAfter: return "Opened after"
        case .searchLast: return "Last"
        case .agent: return "Agent"
        case .agentSearches: return "Searches"
        case .codeEdits: return "Code edits"
        case .readFirst: return "Read first"
        case .lastActive: return "Last active"
        case .agentNudges: return "Nudges"
        case .nudgeWhen: return "When"
        case .nudgeAgent: return "Agent"
        case .nudgeTrigger: return "Set off by"
        case .nudgeAsked: return "Asked to read"
        case .nudgeReadAfter: return "Read after"
        }
    }

    /// The fixed width at the default text size; nil takes what is left.
    func width(_ fit: KnowledgeAnalyticsFit) -> CGFloat? {
        switch self {
        // The Nudges table's agent and what it asked to read share what is left.
        case .document, .search, .agent, .nudgeAgent, .nudgeAsked: return nil
        case .documentOpens: return fit == .compact ? 52 : 88
        case .documentAgents, .documentWritten, .agentWritten, .results: return 64
        case .documentLast, .searchLast, .lastActive: return 84
        case .asked, .agentOpens: return 56
        case .openedAfter: return 250
        case .agentSearches: return 68
        case .codeEdits: return 72
        case .readFirst: return 104
        // "3 · 1 not followed"; compact keeps "3 · 1".
        case .agentNudges: return fit == .compact ? 60 : 136
        case .nudgeWhen: return 76
        case .nudgeTrigger: return 104
        case .nudgeReadAfter: return fit == .compact ? 60 : 92
        }
    }

    /// Numbers and dates sit right; names and chips left.
    var isLeading: Bool {
        switch self {
        case .document, .search, .agent, .openedAfter, .nudgeWhen, .nudgeAgent, .nudgeTrigger, .nudgeAsked: return true
        default: return false
        }
    }

    /// The order the first click on the header gives: names A to Z, numbers and dates largest and latest first.
    var ascendingFirst: Bool {
        switch self {
        case .document, .search, .agent, .nudgeAgent, .nudgeTrigger: return true
        default: return false
        }
    }

    static func columns(of table: KnowledgeAnalyticsTable, fit: KnowledgeAnalyticsFit) -> [KnowledgeAnalyticsColumn] {
        switch (table, fit) {
        case (.documents, .wide): return [.document, .documentOpens, .documentAgents, .documentWritten, .documentLast]
        case (.documents, .narrow): return [.document, .documentOpens, .documentLast]
        case (.documents, .compact): return [.document, .documentOpens]
        case (.searches, .wide): return [.search, .asked, .results, .openedAfter, .searchLast]
        case (.searches, .narrow): return [.search, .asked, .results, .searchLast]
        case (.searches, .compact): return [.search, .asked, .results]
        // Written gives way to Nudges in wide: eight columns left the name no room at 760pt.
        case (.agents, .wide): return [.agent, .agentSearches, .agentOpens, .codeEdits, .readFirst, .agentNudges, .lastActive]
        case (.agents, .narrow): return [.agent, .codeEdits, .readFirst, .agentNudges, .lastActive]
        case (.agents, .compact): return [.agent, .readFirst, .agentNudges]
        case (.nudges, .wide): return [.nudgeWhen, .nudgeAgent, .nudgeTrigger, .nudgeAsked, .nudgeReadAfter]
        case (.nudges, .narrow): return [.nudgeWhen, .nudgeAgent, .nudgeAsked, .nudgeReadAfter]
        // The narrowest pane says when, the feature and what set it off under the agent.
        case (.nudges, .compact): return [.nudgeAgent, .nudgeReadAfter]
        }
    }
}

/// What one cell of a table shows.
enum KnowledgeAnalyticsCell: Equatable, Sendable {
    /// The row's name, with a quiet line under it.
    case title(String, sub: String?, mono: Bool)
    /// A number or a time ("3 d ago").
    case text(String)
    /// Nothing: "—".
    case dash(help: String?)
    /// A number with a bar before it, as a share of the largest of its column.
    case bar(String, fraction: Double)
    /// A problem, in the warm colour (never / none / no), and a grey note beside it ("had index").
    case flag(String, help: String, note: String?)
    /// Document slugs.
    case chips([String], more: Int)
    /// An agent's nudges ("3 · 1 not followed"); a click lists them (`KnowledgeAnalyticsNudgesCell`).
    case nudges(KnowledgeAnalyticsNudgeCount, agent: KnowledgeAnalyticsAgent)
}

struct KnowledgeAnalyticsRow: Identifiable, Equatable, Sendable {
    var id: String
    var cells: [KnowledgeAnalyticsColumn: KnowledgeAnalyticsCell]
    /// A document nobody opened: drawn quieter.
    var isDim = false
    /// A document row opens that document.
    var slug: String?
    /// The line under the name in the narrowest pane, for what its dropped columns said ("10 code edits").
    var compactSub: String?
}

/// The table on show: the report's rows of one table, filtered, sorted and cut to what is
/// shown. Pure and `Sendable`: made off main whenever the report or what the operator picked changes.
struct KnowledgeAnalyticsListing: Equatable, Sendable {
    static let pageSize = 10

    var table: KnowledgeAnalyticsTable
    var rows: [KnowledgeAnalyticsRow]
    /// The rows after the filter, shown or not.
    var total: Int
    var sort: KnowledgeAnalyticsSort?

    /// How many rows "Show N more" adds; 0 when every row is shown.
    var more: Int { min(Self.pageSize, total - rows.count) }

    /// Never opened. A deleted document is not one any more, so it is never a problem.
    static func isProblem(_ row: KnowledgeUsageReport.DocumentRow) -> Bool { row.exists && row.opens == 0 }
    /// The last time it was asked through the tool, it found nothing.
    static func isProblem(_ row: KnowledgeUsageReport.SearchRow) -> Bool { row.lastHitCount == 0 }
    static func isProblem(_ row: KnowledgeUsageReport.AgentRow) -> Bool { row.readBeforeFirstEdit == false }

    /// - `extraRows`: how many rows are shown beyond the first `pageSize`.
    /// - `nudges`: each agent's homework nudges in the period, for the Agents table.
    static func make(report: KnowledgeUsageReport, table: KnowledgeAnalyticsTable, problemsOnly: Bool,
                     sort: KnowledgeAnalyticsSort?, extraRows: Int, now: Date,
                     nudges: [UUID: KnowledgeAnalyticsNudgeCount] = [:]) -> KnowledgeAnalyticsListing {
        let limit = pageSize + max(0, extraRows)
        let column = sort.flatMap { KnowledgeAnalyticsColumn(rawValue: $0.column) }
        let ascending = sort?.ascending ?? false
        let rows: [KnowledgeAnalyticsRow]
        let total: Int
        switch table {
        case .documents:
            let kept = ordered(problemsOnly ? report.documents.filter(isProblem) : report.documents, ascending: ascending,
                               key: column.map { column in { documentKey($0, column) } })
            let peak = max(1, report.documents.map(\.opens).max() ?? 1)
            total = kept.count
            rows = kept.prefix(limit).map { documentRow($0, peak: peak, now: now) }
        case .searches:
            let kept = ordered(problemsOnly ? report.searches.filter(isProblem) : report.searches, ascending: ascending,
                               key: column.map { column in { searchKey($0, column) } })
            total = kept.count
            rows = kept.prefix(limit).map { searchRow($0, now: now) }
        case .agents:
            let kept = ordered(problemsOnly ? report.agents.filter(isProblem) : report.agents, ascending: ascending,
                               key: column.map { column in { agentKey($0, column, nudges: nudges) } })
            total = kept.count
            rows = kept.prefix(limit).map { agentRow($0, now: now, nudges: nudges[$0.session]) }
        case .nudges:
            // Listed by `KnowledgeAnalyticsNudgeListing`, from the nudges rather than the report.
            total = 0
            rows = []
        }
        return KnowledgeAnalyticsListing(table: table, rows: rows, total: total, sort: column == nil ? nil : sort)
    }

    /// "just now", "5 h ago", "3 d ago"; nil for no date.
    static func ago(_ date: Date?, now: Date) -> String? {
        guard let date else { return nil }
        let hours = now.timeIntervalSince(date) / 3600
        if hours < 1 { return "just now" }
        if hours < 24 { return "\(Int(hours)) h ago" }
        return "\(Int(hours / 24)) d ago"
    }

    // MARK: Sorting

    private enum Key {
        case number(Double)
        case text(String)

        static func < (a: Key, b: Key) -> Bool {
            switch (a, b) {
            case (.number(let x), .number(let y)): return x < y
            case (.text(let x), .text(let y)): return x.localizedCaseInsensitiveCompare(y) == .orderedAscending
            case (.number, .text): return true
            case (.text, .number): return false
            }
        }
    }

    /// The rows by `key`; rows equal in it keep the report's order, and rows without a value
    /// (never opened, a file search's results) come last in both directions. No key: as they are.
    private static func ordered<Row>(_ rows: [Row], ascending: Bool, key: ((Row) -> Key?)?) -> [Row] {
        guard let key else { return rows }
        let keyed = rows.enumerated().map { (offset: $0.offset, row: $0.element, key: key($0.element)) }
        return keyed.sorted { a, b in
            switch (a.key, b.key) {
            case (nil, nil): return a.offset < b.offset
            case (nil, _): return false
            case (_, nil): return true
            case (let x?, let y?):
                if x < y { return ascending }
                if y < x { return !ascending }
                return a.offset < b.offset
            }
        }.map(\.row)
    }

    private static func date(_ date: Date?) -> Key? { date.map { .number($0.timeIntervalSince1970) } }

    private static func documentKey(_ row: KnowledgeUsageReport.DocumentRow, _ column: KnowledgeAnalyticsColumn) -> Key? {
        switch column {
        case .document: return .text(row.title)
        case .documentOpens: return .number(Double(row.opens))
        case .documentAgents: return .number(Double(row.agents))
        case .documentWritten: return .number(Double(row.writes))
        case .documentLast: return date(row.lastOpened)
        default: return nil
        }
    }

    private static func searchKey(_ row: KnowledgeUsageReport.SearchRow, _ column: KnowledgeAnalyticsColumn) -> Key? {
        switch column {
        case .search: return .text(row.query)
        case .asked: return .number(Double(row.count))
        case .results: return row.lastHitCount.map { .number(Double($0)) }
        case .openedAfter: return .number(Double(row.openedAfter.count))
        case .searchLast: return date(row.last)
        default: return nil
        }
    }

    private static func agentKey(_ row: KnowledgeUsageReport.AgentRow, _ column: KnowledgeAnalyticsColumn,
                                 nudges: [UUID: KnowledgeAnalyticsNudgeCount]) -> Key? {
        switch column {
        case .agent: return .text(name(of: row))
        case .agentSearches: return .number(Double(row.searches))
        case .agentOpens: return .number(Double(row.opens))
        case .agentWritten: return .number(Double(row.writes))
        case .codeEdits: return .number(Double(row.codeEdits))
        case .readFirst: return row.readBeforeFirstEdit.map { .number($0 ? 1 : 0) }
        case .lastActive: return date(row.lastSeen)
        case .agentNudges: return nudges[row.session].map { .number(Double($0.nudges)) }
        default: return nil
        }
    }

    // MARK: Rows

    private static func count(_ value: Int) -> KnowledgeAnalyticsCell { value == 0 ? .dash(help: nil) : .text(String(value)) }
    private static func time(_ date: Date?, now: Date) -> KnowledgeAnalyticsCell { ago(date, now: now).map { .text($0) } ?? .dash(help: nil) }

    private static func name(of row: KnowledgeUsageReport.AgentRow) -> String {
        row.agent.isEmpty ? "Terminal \(row.session.uuidString.prefix(8))" : row.agent
    }

    /// What a deleted document's row says beside its slug.
    static let deletedNote = "deleted"

    private static func documentRow(_ row: KnowledgeUsageReport.DocumentRow, peak: Int, now: Date) -> KnowledgeAnalyticsRow {
        let opened = ago(row.lastOpened, now: now).map { "opened " + $0 }
        // Deleted since: the slug is all that is left of it, with a grey "deleted" beside it.
        // It opens nothing and is never "never opened".
        guard row.exists else {
            return KnowledgeAnalyticsRow(id: "document:" + row.slug, cells: [
                .document: .title(row.slug, sub: deletedNote, mono: false),
                .documentOpens: row.opens == 0 ? .dash(help: "Deleted since. No agent opened it in this period")
                    : .bar(String(row.opens), fraction: Double(row.opens) / Double(peak)),
                .documentAgents: count(row.agents),
                .documentWritten: count(row.writes),
                .documentLast: time(row.lastOpened, now: now),
            ], isDim: true, slug: nil, compactSub: opened.map { deletedNote + " · " + $0 } ?? deletedNote)
        }
        return KnowledgeAnalyticsRow(id: "document:" + row.slug, cells: [
            .document: .title(row.title.isEmpty ? row.slug : row.title, sub: row.area.isEmpty ? row.slug : "\(row.area) · \(row.slug)", mono: false),
            .documentOpens: row.opens == 0 ? .flag("never", help: "No agent opened it in this period", note: nil)
                : .bar(String(row.opens), fraction: Double(row.opens) / Double(peak)),
            .documentAgents: count(row.agents),
            .documentWritten: count(row.writes),
            .documentLast: time(row.lastOpened, now: now),
        ], isDim: row.opens == 0, slug: row.slug, compactSub: opened)
    }

    private static func searchRow(_ row: KnowledgeUsageReport.SearchRow, now: Date) -> KnowledgeAnalyticsRow {
        let results: KnowledgeAnalyticsCell
        switch row.lastHitCount {
        case nil: results = .dash(help: "A search of the files (Grep, rg): its results are not counted")
        case 0?: results = .flag("none", help: "Agents looked for this and the knowledge base has nothing", note: nil)
        case let hits?: results = .text(String(hits))
        }
        return KnowledgeAnalyticsRow(id: "search:" + row.id, cells: [
            .search: .title(row.query, sub: row.lastHitCount == nil ? "file search" : nil, mono: true),
            .asked: .text(String(row.count)),
            .results: results,
            .openedAfter: row.openedAfter.isEmpty ? .dash(help: nil)
                : .chips(Array(row.openedAfter.prefix(2)), more: max(0, row.openedAfter.count - 2)),
            .searchLast: time(row.last, now: now),
        ])
    }

    private static func agentRow(_ row: KnowledgeUsageReport.AgentRow, now: Date, nudges: KnowledgeAnalyticsNudgeCount?) -> KnowledgeAnalyticsRow {
        let readFirst: KnowledgeAnalyticsCell
        switch row.readBeforeFirstEdit {
        case nil: readFirst = .dash(help: "It never edited code")
        case true?: readFirst = .text("yes")
        case false?:
            readFirst = .flag("no", help: row.startedWithIndex
                ? "It edited code before any search or open in the knowledge base. It was launched with the index in its prompt, which is not counted as reading."
                : "It edited code before any search or open in the knowledge base",
                note: row.startedWithIndex ? "had index" : nil)
        }
        return KnowledgeAnalyticsRow(id: "agent:" + row.session.uuidString, cells: [
            .agent: .title(name(of: row), sub: nil, mono: false),
            .agentSearches: count(row.searches),
            .agentOpens: count(row.opens),
            .agentWritten: count(row.writes),
            .codeEdits: count(row.codeEdits),
            .readFirst: readFirst,
            .agentNudges: nudges.map { .nudges($0, agent: KnowledgeAnalyticsAgent(session: row.session, name: name(of: row))) }
                ?? .dash(help: "No homework nudge in this period"),
            .lastActive: time(row.lastSeen, now: now),
        ], compactSub: row.codeEdits == 0 ? "no code edits" : "\(row.codeEdits) code edit\(row.codeEdits == 1 ? "" : "s")")
    }
}

extension KnowledgeAnalyticsTable {
    /// The words on the table's "only problems" toggle. The Searches card says "N found nothing"
    /// (searches); this toggle counts queries, so it has its own words.
    var problemsLabel: String {
        switch self {
        case .documents: "Never opened"
        case .searches: "Still unanswered"
        case .agents: "Edited without reading"
        case .nudges: "Not followed"
        }
    }

    /// The toggle's rule, as its tooltip.
    var problemsHelp: String {
        switch self {
        case .documents: "Only the documents no agent opened in this period"
        case .searches: "Only the queries whose latest search through the tool found nothing. "
            + "A query that found something later is answered and not listed, so this is fewer than the searches that found nothing."
        case .agents: "Only the agents that edited code before any search or open in the knowledge base"
        case .nudges: "Only the nudges with an item the agent did not read after it"
        }
    }
}
