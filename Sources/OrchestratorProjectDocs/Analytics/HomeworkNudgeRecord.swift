import Foundation

/// One nudge of the homework check, as `kb-analytics.sqlite` keeps it (table `nudges`, schema
/// v3): when, to which terminal, why, and what it asked to read. Whether each item was read
/// after it is worked out from the terminal's read list while its conversation goes on
/// (`HomeworkNudgeReport`), and stored on the row (`readAfter`) when that list is cleared:
/// the terminal closed, `/clear`, a fresh start. After that the answer no longer changes.
public struct HomeworkNudgeRecord: Equatable, Sendable {
    public struct Item: Equatable, Sendable, Codable {
        public enum Kind: String, Sendable, Codable { case file, knowledge }
        public var kind: Kind
        /// A file: its path relative to the checkout. A document: its slug.
        public var name: String
        /// A file: its real path (what the read list holds). Nil for a document.
        public var realPath: String?
        /// The words of the text that named it, as written (a few, cut short).
        public var words: [String]

        public init(kind: Kind, name: String, realPath: String? = nil, words: [String]) {
            self.kind = kind
            self.name = name
            self.realPath = realPath
            self.words = words
        }

        enum CodingKeys: String, CodingKey { case kind, name, realPath = "real_path", words }
    }

    /// The row id; 0 until stored.
    public var id: Int64
    public var at: Date
    public var project: UUID
    public var session: UUID
    public var agent: String
    /// The feature the check was on for; nil for Always On without one.
    public var feature: String?
    /// `claude` or `grok`.
    public var engine: String
    /// `answer`, `message` or `comment` (`HomeworkCheckCall.Trigger`).
    public var trigger: String
    public var items: [Item]
    /// The start of the text that set it off.
    public var excerpt: String
    /// One per `items`: what was read after the nudge, stored when the conversation ended.
    /// Nil while it goes on.
    public var readAfter: [Bool]?

    /// How much of the text is kept.
    public static let excerptLimit = 300

    public init(id: Int64 = 0, at: Date = Date(), project: UUID, session: UUID, agent: String, feature: String?,
                engine: String, trigger: String, items: [Item], excerpt: String, readAfter: [Bool]? = nil) {
        self.id = id
        self.at = at
        self.project = project
        self.session = session
        self.agent = agent
        self.feature = feature
        self.engine = engine
        self.trigger = trigger
        self.items = items
        self.excerpt = String(excerpt.prefix(Self.excerptLimit))
        self.readAfter = readAfter
    }

    /// Which of `items` the terminal's read list holds.
    public func readAfter(in list: HomeworkReadList) -> [Bool] {
        items.map { item in
            switch item.kind {
            case .file: return item.realPath.map(list.files.contains) ?? false
            case .knowledge: return list.knowledge.contains(item.name)
            }
        }
    }
}

/// A terminal's conversation ended at `before`: its nudges until then were answered by `reads`.
struct HomeworkNudgeSettle: Sendable {
    var project: UUID
    var session: UUID
    var before: Date
    var reads: HomeworkReadList
}

/// A nudge with what became of each item: read after it or not.
public struct HomeworkNudgeRow: Equatable, Sendable {
    public var record: HomeworkNudgeRecord
    /// One per `record.items`, in their order.
    public var readAfter: [Bool]

    /// An item was left unread.
    public var notFollowed: Bool { readAfter.contains(false) }
}

/// The nudges of a project for the Analytics page (slice 5) and `docs_kb_usage`: read off the
/// caller's thread (the recorder's queue, then the read list's). A nudge whose conversation
/// ended carries its stored answer; the others are read against the terminal's list now.
public enum HomeworkNudgeReport {
    /// Latest first. `session` narrows to one terminal; `since` nil is every nudge.
    public static func rows(usage: KnowledgeUsageRecorder, reads: HomeworkReads?, project: UUID,
                            session: UUID? = nil, since: Date? = nil) async -> [HomeworkNudgeRow] {
        // A list cleared just now hands its answers to the recorder as it is stored: store it
        // first, so those rows come back settled, not read against the new empty list.
        await reads?.flush()
        let records = await usage.nudges(project: project, session: session, since: since)
        var lists: [UUID: HomeworkReadList] = [:]
        var rows: [HomeworkNudgeRow] = []
        for record in records {
            if let settled = record.readAfter, settled.count == record.items.count {
                rows.append(HomeworkNudgeRow(record: record, readAfter: settled))
                continue
            }
            if lists[record.session] == nil {
                lists[record.session] = await reads?.reads(project: project, terminal: record.session) ?? HomeworkReadList()
            }
            let list = lists[record.session] ?? HomeworkReadList()
            rows.append(HomeworkNudgeRow(record: record, readAfter: record.readAfter(in: list)))
        }
        return rows
    }
}
