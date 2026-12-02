import Foundation
import OrchestratorProjectDocs

/// How many nudges an agent had in the period, and how many of them left an item unread:
/// the Agents table's Nudges column.
struct KnowledgeAnalyticsNudgeCount: Equatable, Sendable {
    var nudges: Int
    var notFollowed: Int

    static func make(_ rows: [HomeworkNudgeRow]) -> [UUID: KnowledgeAnalyticsNudgeCount] {
        var out: [UUID: KnowledgeAnalyticsNudgeCount] = [:]
        for row in rows {
            out[row.record.session, default: .init(nudges: 0, notFollowed: 0)].nudges += 1
            if row.notFollowed { out[row.record.session]?.notFollowed += 1 }
        }
        return out
    }
}

/// The Nudges table on show (feature `homework-check`, D13): the period's nudges narrowed to an
/// agent and to "Not followed", sorted and cut to what is shown, with the totals of its header
/// line. Pure and `Sendable`: made off main, like `KnowledgeAnalyticsListing`.
struct KnowledgeAnalyticsNudgeListing: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        var isKnowledge: Bool
        /// A file's path relative to the checkout, a document's slug.
        var name: String
        var read: Bool

        /// What a chip says: a file's name, "knowledge <slug>".
        var short: String {
            isKnowledge ? "knowledge " + name : (name as NSString).lastPathComponent
        }
    }

    struct Row: Identifiable, Equatable, Sendable {
        var id: Int64
        /// "8 h ago".
        var when: String
        var agent: String
        var isGrok: Bool
        /// The feature, or "Always On, no feature".
        var feature: String
        /// "Agent's answer", "Your message", "Your comment".
        var trigger: String
        var items: [Item]
        /// The words that set it off.
        var excerpt: String

        var read: Int { items.reduce(0) { $0 + ($1.read ? 1 : 0) } }
        var notFollowed: Bool { read < items.count }
    }

    /// The rows shown.
    var rows: [Row]
    /// The rows after both filters, shown or not.
    var total: Int
    /// The header line's totals, over the period and the agent (not "Not followed").
    var nudges: Int
    var itemsAsked: Int
    var readAfter: Int
    /// The nudges with an item left unread: the toggle's count.
    var notFollowed: Int
    var agent: KnowledgeAnalyticsAgent?
    var sort: KnowledgeAnalyticsSort?

    var more: Int { min(KnowledgeAnalyticsListing.pageSize, total - rows.count) }

    static func triggerLabel(_ trigger: String) -> String {
        switch trigger {
        case "message": return "Your message"
        case "comment": return "Your comment"
        default: return "Agent's answer"
        }
    }

    /// `rows` come latest first (`HomeworkNudgeReport.rows`), which is the order without a sort.
    static func make(rows: [HomeworkNudgeRow], agent: KnowledgeAnalyticsAgent?, notFollowedOnly: Bool,
                     sort: KnowledgeAnalyticsSort?, extraRows: Int, now: Date) -> KnowledgeAnalyticsNudgeListing {
        let mine = agent.map { agent in rows.filter { $0.record.session == agent.session } } ?? rows
        var itemsAsked = 0, readAfter = 0, notFollowed = 0
        for row in mine {
            itemsAsked += row.readAfter.count
            readAfter += row.readAfter.reduce(0) { $0 + ($1 ? 1 : 0) }
            if row.notFollowed { notFollowed += 1 }
        }
        let kept = notFollowedOnly ? mine.filter(\.notFollowed) : mine
        let sortable = KnowledgeAnalyticsColumn.columns(of: .nudges, fit: .wide)
        let column = sort.flatMap { KnowledgeAnalyticsColumn(rawValue: $0.column) }.flatMap { sortable.contains($0) ? $0 : nil }
        let ordered = order(kept, by: column, ascending: sort?.ascending ?? false)
        let limit = KnowledgeAnalyticsListing.pageSize + max(0, extraRows)
        return KnowledgeAnalyticsNudgeListing(
            rows: ordered.prefix(limit).map { row($0, now: now) }, total: kept.count,
            nudges: mine.count, itemsAsked: itemsAsked, readAfter: readAfter, notFollowed: notFollowed,
            agent: agent, sort: column == nil ? nil : sort)
    }

    /// Equal keys keep the latest-first order.
    private static func order(_ rows: [HomeworkNudgeRow], by column: KnowledgeAnalyticsColumn?, ascending: Bool) -> [HomeworkNudgeRow] {
        guard let column else { return rows }
        func fraction(_ row: HomeworkNudgeRow) -> Double {
            row.readAfter.isEmpty ? 1 : Double(row.readAfter.filter { $0 }.count) / Double(row.readAfter.count)
        }
        let before: (HomeworkNudgeRow, HomeworkNudgeRow) -> Bool? = { a, b in
            switch column {
            case .nudgeWhen: return a.record.at == b.record.at ? nil : a.record.at < b.record.at
            case .nudgeAgent:
                let order = a.record.agent.localizedCaseInsensitiveCompare(b.record.agent)
                return order == .orderedSame ? nil : order == .orderedAscending
            case .nudgeTrigger:
                let x = triggerLabel(a.record.trigger), y = triggerLabel(b.record.trigger)
                return x == y ? nil : x < y
            case .nudgeAsked: return a.items.count == b.items.count ? nil : a.items.count < b.items.count
            case .nudgeReadAfter:
                let x = fraction(a), y = fraction(b)
                if x != y { return x < y }
                return a.items.count == b.items.count ? nil : a.items.count < b.items.count
            default: return nil
            }
        }
        return rows.enumerated().sorted { a, b in
            guard let less = before(a.element, b.element) else { return a.offset < b.offset }
            return less == ascending
        }.map(\.element)
    }

    private static func row(_ row: HomeworkNudgeRow, now: Date) -> Row {
        let record = row.record
        return Row(
            id: record.id,
            when: KnowledgeAnalyticsListing.ago(record.at, now: now) ?? "",
            agent: record.agent.isEmpty ? "Terminal \(record.session.uuidString.prefix(8))" : record.agent,
            isGrok: record.engine == "grok",
            feature: record.feature ?? "Always On, no feature",
            trigger: triggerLabel(record.trigger),
            items: zip(record.items, row.readAfter).map { Item(isKnowledge: $0.kind == .knowledge, name: $0.name, read: $1) },
            excerpt: record.excerpt.replacingOccurrences(of: "\n", with: " "))
    }
}

private extension HomeworkNudgeRow {
    var items: [HomeworkNudgeRecord.Item] { record.items }
}
