import Foundation

/// What the Analytics page and `docs_kb_usage` show. Pure: made from rows, no I/O.
public struct KnowledgeUsageReport: Equatable, Sendable {
    public enum Period: Equatable, Sendable {
        case days(Int), all   // the page offers 7, 30, all

        /// The first moment of the period: the start of the day `n - 1` days before today, so
        /// `.days(7)` is today and the six days before it. Nil for `.all`.
        public func start(now: Date, calendar: Calendar = .current) -> Date? {
            guard case .days(let days) = self else { return nil }
            let today = calendar.startOfDay(for: now)
            return calendar.date(byAdding: .day, value: -(max(days, 1) - 1), to: today) ?? today
        }
    }

    public struct Totals: Equatable, Sendable {
        public var searches: Int
        public var emptySearches: Int        // tool searches that returned nothing
        public var opens: Int
        public var writes: Int
        public var agentsThatEditedCode: Int
        public var agentsThatReadFirst: Int  // of those: a search or an open before the first code edit
        public var agentsStartedWithIndex: Int   // agents of the period launched with the index in their prompt
    }
    public struct DocumentRow: Equatable, Sendable, Identifiable {   // every document of the knowledge base, opened or not, and those used and deleted since
        public var slug: String, title: String, area: String
        public var opens: Int, agents: Int, writes: Int
        public var lastOpened: Date?
        /// False for a slug known only from events: the document was used in the period and
        /// deleted since. Such a row is listed, never counted in "of N documents" and never "never opened".
        public var exists: Bool
        public var id: String { slug }
    }
    public struct SearchRow: Equatable, Sendable, Identifiable {     // one per query, compared trimmed and lower-cased
        public var query: String
        public var count: Int, emptyCount: Int
        public var lastHitCount: Int?        // nil: a file search
        public var openedAfter: [String]     // slugs, most opened first
        public var last: Date
        public var id: String { query.lowercased() }
    }
    public struct AgentRow: Equatable, Sendable, Identifiable {
        public var session: UUID, agent: String
        public var searches: Int, opens: Int, writes: Int, codeEdits: Int
        public var readBeforeFirstEdit: Bool?   // nil: it never edited code
        public var startedWithIndex: Bool       // launched with the index in its prompt
        public var opened: [String]             // slugs, in the order first opened
        public var queries: [String]            // in the order first asked
        public var lastSeen: Date
        public var id: UUID { session }
    }
    public struct DayRow: Equatable, Sendable, Identifiable {
        public var day: Date
        public var searches: Int, opens: Int, writes: Int
        public var id: Date { day }
    }

    public var period: Period
    public var totals: Totals
    public var documents: [DocumentRow]   // most opened first, never-opened last by title
    public var searches: [SearchRow]      // most asked first
    public var agents: [AgentRow]         // latest first
    public var days: [DayRow]             // every day of the period, oldest first, zeros included (.all: from the first event)
    public var isEmpty: Bool              // no event and no agent in the period

    /// How long after a search an open still counts as "opened after" it.
    public static let openedAfterWindow: TimeInterval = 600
    /// The slug of `knowledge/INDEX.md`: counted as an open, never a document.
    public static let indexSlug = "INDEX"

    /// - `events`: the project's events. Those before the period are left out of every count
    ///   and only used for "read first" and "started with the index" (an agent's launch and
    ///   its first code edit can be older than the period).
    /// - `agents`: the project's agent rows; those last seen before the period are left out.
    public static func make(events: [KnowledgeUsageEvent], agents: [AgentWorkRecord],
                            documents: [(slug: String, title: String, area: String)],
                            period: Period, now: Date, calendar: Calendar = .current) -> KnowledgeUsageReport {
        let start = period.start(now: now, calendar: calendar)
        var builder = Builder(events: events, start: start)
        builder.readEvents()
        let (agentRows, edited, readFirst) = builder.agentRows(start.map { start in agents.filter { $0.lastSeen >= start } } ?? agents)
        let days = builder.dayRows(period: period, now: now, calendar: calendar)
        var totals = builder.totals
        totals.agentsThatEditedCode = edited
        totals.agentsThatReadFirst = readFirst
        totals.agentsStartedWithIndex = agentRows.reduce(0) { $0 + ($1.startedWithIndex ? 1 : 0) }
        return KnowledgeUsageReport(
            period: period, totals: totals,
            documents: builder.documentRows(documents),
            searches: builder.searchRows(),
            agents: agentRows,
            days: days,
            isEmpty: builder.inPeriod.isEmpty && agentRows.isEmpty
        )
    }
}

// MARK: - Building

/// One pass over the events, then one function per table. Sessions, documents and queries are
/// numbered once (a dictionary lookup per event) and counted in arrays.
private struct Builder {
    private struct SessionUse {
        let session: UUID
        var agent = ""
        var searches = 0, opens = 0, writes = 0
        var opened: [String] = [], openedSeen: Set<String> = []
        var queries: [String] = [], queriesSeen: Set<Int> = []
        var lastEvent: Date?
        /// Its first search or open ever, before the period included.
        var firstRead: Date?
        /// It has an `index` event, before the period included.
        var startedWithIndex = false
        /// Its opens of documents in the period, oldest first: (when, slug, the event's index).
        var documentOpens: [(at: Date, slug: String, event: Int)] = []
    }

    private struct DocumentUse {
        var opens = 0, writes = 0
        var sessions: Set<Int> = []
        var lastOpened: Date?
    }

    private struct QueryUse {
        var query: String
        var count = 0, emptyCount = 0
        var lastHitCount: Int?
        var last: Date
        /// Its searches: (the event's index, the session's number).
        var asked: [(event: Int, session: Int)] = []
    }

    let events: [KnowledgeUsageEvent]
    /// The events of the period: a suffix of `events`.
    let inPeriod: Range<Int>
    var totals = KnowledgeUsageReport.Totals(searches: 0, emptySearches: 0, opens: 0, writes: 0, agentsThatEditedCode: 0, agentsThatReadFirst: 0, agentsStartedWithIndex: 0)

    private var sessions: [SessionUse] = []
    private var sessionNumber: [UUID: Int] = [:]
    private var documents: [String: DocumentUse] = [:]
    private var queries: [QueryUse] = []
    private var queryNumber: [String: Int] = [:]
    /// A query as written → its row, so a repeated query is trimmed and lower-cased once.
    private var queryNumberAsWritten: [String: Int] = [:]

    init(events: [KnowledgeUsageEvent], start: Date?) {
        // The database returns them oldest first; anything else is put in order.
        var sorted = true
        for i in events.indices.dropFirst() where events[i].at < events[i - 1].at {
            sorted = false
            break
        }
        self.events = sorted ? events : events.enumerated().sorted { a, b in
            a.element.at != b.element.at ? a.element.at < b.element.at : a.offset < b.offset
        }.map(\.element)
        var first = 0
        if let start {
            // The first event at or after `start`.
            var low = 0, high = self.events.count
            while low < high {
                let mid = (low + high) / 2
                if self.events[mid].at < start { low = mid + 1 } else { high = mid }
            }
            first = low
        }
        inPeriod = first..<self.events.count
    }

    mutating func readEvents() {
        for index in events.indices {
            let event = events[index]
            var number: Int?
            if let session = event.session {
                if let known = sessionNumber[session] {
                    number = known
                } else {
                    number = sessions.count
                    sessionNumber[session] = sessions.count
                    sessions.append(SessionUse(session: session))
                }
            }
            let reads = event.kind == .search || event.kind == .open
            if let number, reads, sessions[number].firstRead == nil { sessions[number].firstRead = event.at }
            if let number, event.kind == .index { sessions[number].startedWithIndex = true }
            guard index >= inPeriod.lowerBound else { continue }

            if let number {
                sessions[number].lastEvent = event.at
                if !event.agent.isEmpty { sessions[number].agent = event.agent }
            }
            switch event.kind {
            case .search:
                totals.searches += 1
                let empty = event.source == .tool && (event.hitCount ?? event.hits.count) == 0
                if empty { totals.emptySearches += 1 }
                if let number { sessions[number].searches += 1 }
                guard let row = queryRow(event.query) else { continue }
                queries[row].count += 1
                if empty { queries[row].emptyCount += 1 }
                queries[row].lastHitCount = event.source == .tool ? (event.hitCount ?? event.hits.count) : nil
                queries[row].last = event.at
                if let trimmed = event.query.map(Self.trimmed), trimmed != queries[row].query { queries[row].query = trimmed }
                if let number {
                    queries[row].asked.append((index, number))
                    if sessions[number].queriesSeen.insert(row).inserted { sessions[number].queries.append(queries[row].query) }
                }
            case .open:
                totals.opens += 1
                guard let slug = event.slug, !slug.isEmpty else { continue }
                if let number {
                    sessions[number].opens += 1
                    if sessions[number].openedSeen.insert(slug).inserted { sessions[number].opened.append(slug) }
                }
                guard slug != KnowledgeUsageReport.indexSlug else { continue }
                if let number { sessions[number].documentOpens.append((event.at, slug, index)) }
                var use = documents[slug] ?? DocumentUse()
                use.opens += 1
                use.lastOpened = event.at
                if let number { use.sessions.insert(number) }
                documents[slug] = use
            case .write:
                totals.writes += 1
                if let number { sessions[number].writes += 1 }
                guard let slug = event.slug, !slug.isEmpty, slug != KnowledgeUsageReport.indexSlug else { continue }
                documents[slug, default: DocumentUse()].writes += 1
            case .check, .index:
                break
            }
        }
    }

    private static func trimmed(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The row of a query, compared trimmed and lower-cased; nil for an empty one.
    private mutating func queryRow(_ query: String?) -> Int? {
        guard let query else { return nil }
        if let known = queryNumberAsWritten[query] { return known }
        let trimmed = Self.trimmed(query)
        guard !trimmed.isEmpty else { return nil }
        let key = trimmed.lowercased()
        let row: Int
        if let known = queryNumber[key] {
            row = known
        } else {
            row = queries.count
            queryNumber[key] = row
            queries.append(QueryUse(query: trimmed, last: .distantPast))
        }
        queryNumberAsWritten[query] = row
        return row
    }

    // MARK: Tables

    func documentRows(_ list: [(slug: String, title: String, area: String)]) -> [KnowledgeUsageReport.DocumentRow] {
        var rows: [KnowledgeUsageReport.DocumentRow] = []
        var listed: Set<String> = []
        for document in list where document.slug != KnowledgeUsageReport.indexSlug && listed.insert(document.slug).inserted {
            let use = documents[document.slug] ?? DocumentUse()
            rows.append(.init(slug: document.slug, title: document.title.isEmpty ? document.slug : document.title, area: document.area,
                              opens: use.opens, agents: use.sessions.count, writes: use.writes, lastOpened: use.lastOpened, exists: true))
        }
        // Used in the period, gone since: the slug stands in for the title.
        for (slug, use) in documents where !listed.contains(slug) {
            rows.append(.init(slug: slug, title: slug, area: "", opens: use.opens, agents: use.sessions.count, writes: use.writes, lastOpened: use.lastOpened, exists: false))
        }
        return rows.sorted { a, b in
            if a.opens != b.opens { return a.opens > b.opens }
            let order = a.title.localizedCaseInsensitiveCompare(b.title)
            return order != .orderedSame ? order == .orderedAscending : a.slug < b.slug
        }
    }

    func searchRows() -> [KnowledgeUsageReport.SearchRow] {
        let window = KnowledgeUsageReport.openedAfterWindow
        var rows: [KnowledgeUsageReport.SearchRow] = queries.map { use in
            // Each open counts once for the query, however many of its searches it follows.
            var counted: Set<Int> = []
            var opens: [String: Int] = [:]
            for (index, session) in use.asked {
                let search = events[index]
                let candidates = sessions[session].documentOpens
                // The session's first open at or after the search.
                var low = 0, high = candidates.count
                while low < high {
                    let mid = (low + high) / 2
                    if candidates[mid].at < search.at { low = mid + 1 } else { high = mid }
                }
                let until = search.at.addingTimeInterval(window)
                while low < candidates.count, candidates[low].at <= until {
                    let open = candidates[low]
                    low += 1
                    // An open stored before its search at the same instant came first.
                    guard open.event > index else { continue }
                    if search.source == .tool, !search.hits.contains(open.slug) { continue }
                    if counted.insert(open.event).inserted { opens[open.slug, default: 0] += 1 }
                }
            }
            let openedAfter = opens.sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }.map(\.key)
            return .init(query: use.query, count: use.count, emptyCount: use.emptyCount, lastHitCount: use.lastHitCount,
                         openedAfter: openedAfter, last: use.last)
        }
        rows.sort { a, b in
            if a.count != b.count { return a.count > b.count }
            if a.last != b.last { return a.last > b.last }
            return a.query < b.query
        }
        return rows
    }

    /// The agent rows, how many of them edited code, and how many of those read first.
    func agentRows(_ records: [AgentWorkRecord]) -> ([KnowledgeUsageReport.AgentRow], edited: Int, readFirst: Int) {
        var rows: [KnowledgeUsageReport.AgentRow] = []
        var edited = 0, readFirst = 0
        var seen: Set<UUID> = []
        for record in records where seen.insert(record.session).inserted {
            let use = sessionNumber[record.session].map { sessions[$0] }
            var readBefore: Bool?
            if record.codeEdits > 0 || record.firstCodeEditAt != nil {
                edited += 1
                let read = record.firstCodeEditAt.flatMap { firstEdit in use?.firstRead.map { $0 < firstEdit } } ?? false
                if read { readFirst += 1 }
                readBefore = read
            }
            rows.append(.init(
                session: record.session, agent: record.agent.isEmpty ? (use?.agent ?? "") : record.agent,
                searches: use?.searches ?? 0, opens: use?.opens ?? 0, writes: use?.writes ?? 0, codeEdits: record.codeEdits,
                readBeforeFirstEdit: readBefore, startedWithIndex: use?.startedWithIndex ?? false, opened: use?.opened ?? [], queries: use?.queries ?? [],
                lastSeen: max(record.lastSeen, use?.lastEvent ?? record.lastSeen)
            ))
        }
        // A terminal with events in the period and no hook row (its hooks never reported).
        for use in sessions where !seen.contains(use.session) {
            guard let last = use.lastEvent else { continue }
            rows.append(.init(session: use.session, agent: use.agent, searches: use.searches, opens: use.opens, writes: use.writes,
                              codeEdits: 0, readBeforeFirstEdit: nil, startedWithIndex: use.startedWithIndex, opened: use.opened, queries: use.queries, lastSeen: last))
        }
        rows.sort { a, b in a.lastSeen != b.lastSeen ? a.lastSeen > b.lastSeen : a.session.uuidString < b.session.uuidString }
        return (rows, edited, readFirst)
    }

    func dayRows(period: KnowledgeUsageReport.Period, now: Date, calendar: Calendar) -> [KnowledgeUsageReport.DayRow] {
        let today = calendar.startOfDay(for: now)
        let first: Date
        if let start = period.start(now: now, calendar: calendar) {
            first = start
        } else if let oldest = events.first {
            first = calendar.startOfDay(for: oldest.at)
        } else {
            return []
        }
        // Day starts from the calendar, so a 23- or 25-hour day is one row.
        var rows: [KnowledgeUsageReport.DayRow] = []
        var day = first
        repeat {
            rows.append(.init(day: day, searches: 0, opens: 0, writes: 0))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
            day = next
        } while day <= today

        // The events are in time order: walk the days alongside them.
        var row = 0
        for index in inPeriod {
            let event = events[index]
            while row + 1 < rows.count, event.at >= rows[row + 1].day { row += 1 }
            switch event.kind {
            case .search: rows[row].searches += 1
            case .open: rows[row].opens += 1
            case .write: rows[row].writes += 1
            case .check, .index: break
            }
        }
        return rows
    }
}
