import XCTest
@testable import OrchestratorProjectDocs

final class KnowledgeUsageReportTests: XCTestCase {
    private let project = UUID()
    private let s1 = UUID(), s2 = UUID(), s3 = UUID()
    private let minute: TimeInterval = 60, day: TimeInterval = 86_400

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// 2027-01-15 08:00:00 UTC (1_800_000_000 is that day's 08:00).
    private var now: Date { usageDate(0) }
    private var today: Date { utc.startOfDay(for: now) }

    private let documents: [(slug: String, title: String, area: String)] = [
        ("a", "Alpha", "deploy"), ("b", "beta", "cms"), ("c", "Gamma", "cms"), ("d", "Delta", "dev"),
    ]

    private func event(_ kind: KnowledgeUsageEvent.Kind, _ at: TimeInterval, _ session: UUID?, slug: String? = nil, query: String? = nil,
                       hits: [String] = [], hitCount: Int? = nil, source: KnowledgeUsageEvent.Source = .tool, agent: String = "") -> KnowledgeUsageEvent {
        KnowledgeUsageEvent(at: now.addingTimeInterval(at), project: project, session: session, agent: agent, kind: kind, source: source,
                            slug: slug, query: query, hits: hits, hitCount: hitCount)
    }

    private func search(_ at: TimeInterval, _ session: UUID?, _ query: String, hits: [String]) -> KnowledgeUsageEvent {
        event(.search, at, session, query: query, hits: hits, hitCount: hits.count)
    }

    private func grep(_ at: TimeInterval, _ session: UUID?, _ pattern: String) -> KnowledgeUsageEvent {
        event(.search, at, session, query: pattern, source: .file)
    }

    private func open(_ at: TimeInterval, _ session: UUID?, _ slug: String) -> KnowledgeUsageEvent {
        event(.open, at, session, slug: slug, source: .file)
    }

    private func agent(_ session: UUID, _ name: String = "w", first: TimeInterval = -3_600, last: TimeInterval = -60, calls: Int = 10,
                       edits: Int = 0, firstEdit: TimeInterval? = nil) -> AgentWorkRecord {
        AgentWorkRecord(project: project, session: session, agent: name, firstSeen: now.addingTimeInterval(first), lastSeen: now.addingTimeInterval(last),
                        toolCalls: calls, codeEdits: edits, firstCodeEditAt: firstEdit.map(now.addingTimeInterval))
    }

    private func make(_ events: [KnowledgeUsageEvent], _ agents: [AgentWorkRecord] = [], period: KnowledgeUsageReport.Period = .days(7),
                      documents: [(slug: String, title: String, area: String)]? = nil) -> KnowledgeUsageReport {
        KnowledgeUsageReport.make(events: events, agents: agents, documents: documents ?? self.documents, period: period, now: now, calendar: utc)
    }

    // MARK: Opened after (D7)

    func testOpenedAfterIsTheSameSessionWithinTenMinutesAndForAToolSearchAmongItsHits() {
        let t: TimeInterval = -3_600
        let report = make([
            search(t, s1, "retry", hits: ["a", "b"]),
            open(t + 30, s2, "a"),                       // another session
            open(t + 1 * minute, s1, "a"),               // counts
            open(t + 2 * minute, s1, "c"),               // not among the hits
            open(t + 10 * minute, s1, "b"),              // exactly ten minutes: counts
            open(t + 10 * minute + 1, s1, "a"),          // too late
        ])
        XCTAssertEqual(report.searches.map(\.query), ["retry"])
        XCTAssertEqual(report.searches[0].openedAfter, ["a", "b"])
        XCTAssertEqual(report.searches[0].lastHitCount, 2)
    }

    func testAfterAFileSearchAnyDocumentCountsButNotTheIndexAndNotAnEarlierOpen() {
        let t: TimeInterval = -3_600
        let report = make([
            open(t - 5, s1, "d"),                        // before the search
            grep(t, s1, "retry.*limit"),
            open(t + 10, s1, "INDEX"),
            open(t + 20, s1, "c"),
            open(t + 30, s1, "c"),
            open(t + 40, s1, "a"),
            event(.write, t + 50, s1, slug: "b"),        // a write is not an open
            open(t + 11 * minute, s1, "b"),
        ])
        XCTAssertEqual(report.searches[0].openedAfter, ["c", "a"], "most opened first")
        XCTAssertNil(report.searches[0].lastHitCount, "a file search has no hit count")
        XCTAssertEqual(report.searches[0].emptyCount, 0)
    }

    func testAnOpenCountsOnceForAQueryAskedTwice() {
        let t: TimeInterval = -3_600
        let report = make([
            search(t, s1, "deploy", hits: ["a"]),
            search(t + 60, s1, "deploy", hits: ["a"]),
            open(t + 90, s1, "a"),
            search(t + 100, s1, "other", hits: ["a"]),
        ])
        let deploy = report.searches.first { $0.query == "deploy" }
        XCTAssertEqual(deploy?.count, 2)
        XCTAssertEqual(deploy?.openedAfter, ["a"])
        XCTAssertEqual(report.searches.first { $0.query == "other" }?.openedAfter, [])
    }

    // MARK: Searches

    func testQueriesAreComparedTrimmedAndLowerCasedMostAskedFirst() {
        let report = make([
            search(-500, s1, "Retry Limits", hits: ["a"]),
            search(-400, s2, "  retry limits\n", hits: []),
            search(-300, s1, "deploy", hits: []),
            grep(-200, s1, "RETRY LIMITS"),
            search(-100, nil, "   ", hits: []),          // an empty query has no row
            event(.search, -90, s1, query: nil, source: .file),
        ])
        XCTAssertEqual(report.searches.map(\.query), ["RETRY LIMITS", "deploy"], "the row shows the query as last written")
        XCTAssertEqual(report.searches.map(\.count), [3, 1])
        XCTAssertEqual(report.searches.map(\.emptyCount), [1, 1])
        XCTAssertEqual(report.searches.map(\.lastHitCount), [nil, 0])
        XCTAssertEqual(report.searches.map(\.last), [now.addingTimeInterval(-200), now.addingTimeInterval(-300)])
        XCTAssertEqual(Set(report.searches.map(\.id)).count, 2)
        XCTAssertEqual([report.totals.searches, report.totals.emptySearches], [6, 3], "totals count every search; empty ones are tool searches with no hit")
    }

    func testSearchesWithTheSameCountAreLatestFirst() {
        let report = make([search(-300, s1, "old", hits: ["a"]), search(-200, s1, "new", hits: ["a"]), search(-100, s1, "newest", hits: ["a"])])
        XCTAssertEqual(report.searches.map(\.query), ["newest", "new", "old"])
    }

    // MARK: Read first (D8)

    func testReadFirstIsTrueFalseOrNil() {
        let report = make([
            open(-900, s1, "a"),                          // s1 read, then edited
            open(-100, s2, "a"),                          // s2 edited, then read
            event(.write, -950, s3, slug: "a"),           // a write is not a read
            event(.check, -940, s3),
        ], [
            agent(s1, "reads", last: -10, edits: 3, firstEdit: -600),
            agent(s2, "edits", last: -20, edits: 1, firstEdit: -600),
            agent(s3, "writes", last: -30, edits: 2, firstEdit: -600),
            agent(UUID(), "idle", last: -40),
        ])
        XCTAssertEqual(report.agents.map(\.agent), ["reads", "edits", "writes", "idle"])
        XCTAssertEqual(report.agents.map(\.readBeforeFirstEdit), [true, false, false, nil])
        XCTAssertEqual(report.agents.map(\.codeEdits), [3, 1, 2, 0])
        XCTAssertEqual([report.totals.agentsThatEditedCode, report.totals.agentsThatReadFirst], [3, 1])
    }

    func testASearchCountsAsReadingAndTheIndexInThePromptDoesNot() {
        let report = make([
            event(.index, -1_000, s1, hitCount: 12, source: .launch),
            search(-900, s2, "anything", hits: []),
            event(.index, -1_000, s2, hitCount: 12, source: .launch),
        ], [
            agent(s1, "index only", last: -10, edits: 1, firstEdit: -600),
            agent(s2, "searched", last: -20, edits: 1, firstEdit: -600),
            agent(s3, "nothing", last: -30, edits: 1, firstEdit: -600),
        ])
        XCTAssertEqual(report.agents.map(\.readBeforeFirstEdit), [false, true, false])
        XCTAssertEqual(report.agents.map(\.startedWithIndex), [true, true, false])
        XCTAssertEqual(report.totals.agentsStartedWithIndex, 2)
        XCTAssertEqual([report.totals.searches, report.totals.opens, report.totals.writes], [1, 0, 0], "an index event is not an open or a search")
        XCTAssertEqual(report.agents.map(\.opens), [0, 0, 0])
        XCTAssertEqual(report.days.reduce(0) { $0 + $1.searches + $1.opens + $1.writes }, 1)
        XCTAssertEqual(report.documents.map(\.opens), [0, 0, 0, 0])
    }

    func testAReadBeforeThePeriodStillCountsForReadFirstButNotInTheTotals() {
        let report = make([
            event(.index, -10 * day - 60, s1, hitCount: 3, source: .launch),
            open(-10 * day, s1, "a"),
        ], [agent(s1, "long", first: -10 * day, last: -60, edits: 5, firstEdit: -9 * day)])
        XCTAssertEqual(report.agents.map(\.readBeforeFirstEdit), [true])
        XCTAssertEqual(report.agents.map(\.startedWithIndex), [true])
        XCTAssertEqual(report.agents.map(\.opens), [0])
        XCTAssertEqual(report.totals.opens, 0)
        XCTAssertEqual(report.documents.first { $0.slug == "a" }?.opens, 0)
        XCTAssertFalse(report.isEmpty)
    }

    // MARK: Agents

    func testAgentRowsLatestFirstWithWhatEachOpenedAndAskedInOrder() {
        let report = make([
            search(-800, s1, "Deploy", hits: ["a"], ),
            open(-790, s1, "b"),
            open(-780, s1, "INDEX"),
            open(-770, s1, "a"),
            open(-760, s1, "b"),
            search(-750, s1, "deploy ", hits: []),
            grep(-740, s1, "limits"),
            event(.write, -730, s1, slug: "c", agent: "named by event"),
            open(-700, s2, "a", ),
            open(-650, nil, "a"),                         // not a terminal: totals only
        ], [agent(s1, "", last: -720), agent(s2, "second", last: -900)])
        XCTAssertEqual(report.agents.map(\.session), [s2, s1], "s2's last event is later than its hook row")
        XCTAssertEqual(report.agents.map(\.lastSeen), [now.addingTimeInterval(-700), now.addingTimeInterval(-720)])
        let first = report.agents[1]
        XCTAssertEqual(first.agent, "named by event", "an unnamed hook row takes the name its events carry")
        XCTAssertEqual([first.searches, first.opens, first.writes], [3, 4, 1])
        XCTAssertEqual(first.opened, ["b", "INDEX", "a"])
        XCTAssertEqual(first.queries, ["Deploy", "limits"], "each query once, as first written")
        XCTAssertNil(first.readBeforeFirstEdit)
        XCTAssertEqual(report.totals.opens, 6)
        XCTAssertEqual(report.documents.first { $0.slug == "a" }?.agents, 2, "distinct terminals")
    }

    func testATerminalWithEventsAndNoHookRowGetsARowAndOldAgentsAreLeftOut() {
        let report = make([open(-300, s1, "a"), event(.index, -200, s3, hitCount: 2, source: .launch, agent: "launched")],
                          [agent(s2, "old", first: -30 * day, last: -8 * day)])
        XCTAssertEqual(report.agents.map(\.session), [s3, s1])
        XCTAssertEqual(report.agents.map(\.agent), ["launched", ""])
        XCTAssertEqual(report.agents.map(\.startedWithIndex), [true, false])
        XCTAssertEqual(report.agents.map(\.readBeforeFirstEdit), [nil, nil])
        XCTAssertEqual(make([], [agent(s2, "old", first: -30 * day, last: -8 * day)], period: .all).agents.map(\.agent), ["old"])
    }

    // MARK: Documents

    func testDocumentsMostOpenedFirstNeverOpenedLastByTitleAndADeletedOneKeepsARow() {
        let report = make([
            open(-900, s1, "c"), open(-800, s2, "c"), open(-700, s1, "c"),
            open(-600, s1, "gone"), open(-500, s1, "gone"),
            open(-400, s1, "INDEX"),
            event(.write, -300, s1, slug: "d"),
            event(.write, -200, s1, slug: "INDEX"),
            event(.write, -100, s1, slug: "removed"),
        ], documents: documents + [("e", "", "dev")])
        XCTAssertEqual(report.documents.map(\.slug), ["c", "gone", "a", "b", "d", "e", "removed"])
        XCTAssertEqual(report.documents.map(\.title), ["Gamma", "gone", "Alpha", "beta", "Delta", "e", "removed"], "never opened: by title, case ignored")
        XCTAssertEqual(report.documents.map(\.opens), [3, 2, 0, 0, 0, 0, 0])
        XCTAssertEqual(report.documents.map(\.agents), [2, 1, 0, 0, 0, 0, 0])
        XCTAssertEqual(report.documents.map(\.writes), [0, 0, 0, 0, 1, 0, 1])
        XCTAssertEqual(report.documents.map(\.area), ["cms", "", "deploy", "cms", "dev", "dev", ""])
        XCTAssertEqual(report.documents.map(\.lastOpened), [now.addingTimeInterval(-700), now.addingTimeInterval(-500), nil, nil, nil, nil, nil])
        XCTAssertEqual(report.documents.map(\.exists), [true, false, true, true, true, true, false],
                       "a slug known only from events is a deleted document: it keeps its row and says so")
        XCTAssertFalse(report.documents.contains { $0.slug == "INDEX" }, "INDEX has no document row")
        XCTAssertEqual([report.totals.opens, report.totals.writes], [6, 3], "INDEX opens and writes count in the totals")
    }

    // MARK: Days

    func testEveryDayOfThePeriodIsPresentWithZeros() {
        let report = make([
            open(-8 * day, s1, "a"),                       // before the period
            search(-6 * day - 8 * 3_600, s1, "q", hits: []),   // the period's first second
            open(-2 * day, s1, "a"), open(-2 * day + 60, s1, "b"), event(.write, -2 * day + 120, s1, slug: "a"),
            event(.check, -3_600, s1),
            open(-60, s1, "a"),
        ])
        XCTAssertEqual(report.days.count, 7)
        XCTAssertEqual(report.days.map(\.day), (0..<7).map { today.addingTimeInterval(Double($0 - 6) * day) })
        XCTAssertEqual(report.days.map(\.searches), [1, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(report.days.map(\.opens), [0, 0, 0, 0, 2, 0, 1])
        XCTAssertEqual(report.days.map(\.writes), [0, 0, 0, 0, 1, 0, 0])
        XCTAssertEqual([report.totals.searches, report.totals.opens, report.totals.writes], [1, 3, 1])
        XCTAssertEqual(make([], period: .days(30)).days.count, 30)
        XCTAssertEqual(make([], period: .days(1)).days.map(\.day), [today])
        XCTAssertEqual(make([], period: .days(0)).days.map(\.day), [today])
    }

    func testAllStartsAtTheFirstEvent() {
        let report = make([open(-40 * day, s1, "a"), open(-60, s1, "b")], period: .all)
        XCTAssertEqual(report.days.count, 41)
        XCTAssertEqual(report.days.first?.day, today.addingTimeInterval(-40 * day))
        XCTAssertEqual(report.days.last?.day, today)
        XCTAssertEqual([report.days.first?.opens, report.days.last?.opens], [1, 1])
        XCTAssertEqual(report.days.reduce(0) { $0 + $1.opens }, 2)
        XCTAssertEqual(report.totals.opens, 2)
        XCTAssertEqual(make([], period: .all).days, [], "no event, no first day")
    }

    func testDaysFollowTheCalendarAcrossAClockChange() {
        var berlin = Calendar(identifier: .gregorian)
        berlin.timeZone = TimeZone(identifier: "Europe/Berlin")!
        // 2027-03-28 is 23 hours long in Berlin.
        let noon = berlin.date(from: DateComponents(year: 2027, month: 3, day: 30, hour: 12))!
        let lateOnTheShortDay = berlin.date(from: DateComponents(year: 2027, month: 3, day: 28, hour: 23, minute: 30))!
        let e = KnowledgeUsageEvent(at: lateOnTheShortDay, project: project, session: s1, kind: .open, source: .file, slug: "a")
        let report = KnowledgeUsageReport.make(events: [e], agents: [], documents: [], period: .days(4), now: noon, calendar: berlin)
        XCTAssertEqual(report.days.map { berlin.component(.day, from: $0.day) }, [27, 28, 29, 30])
        XCTAssertEqual(report.days.map { berlin.component(.hour, from: $0.day) }, [0, 0, 0, 0])
        XCTAssertEqual(report.days.map(\.opens), [0, 1, 0, 0])
    }

    // MARK: Empty, order

    func testIsEmptyMeansNoEventAndNoAgentInThePeriod() {
        let empty = make([])
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(empty.documents.map(\.slug), ["a", "b", "d", "c"], "still every document, by title")
        XCTAssertEqual(empty.totals, .init(searches: 0, emptySearches: 0, opens: 0, writes: 0, agentsThatEditedCode: 0, agentsThatReadFirst: 0, agentsStartedWithIndex: 0))
        XCTAssertEqual(empty.period, .days(7))

        XCTAssertTrue(make([open(-8 * day, s1, "a")], [agent(s1, first: -9 * day, last: -8 * day)]).isEmpty, "all of it before the period")
        XCTAssertFalse(make([open(-8 * day, s1, "a")], period: .all).isEmpty)
        XCTAssertFalse(make([event(.check, -60, nil)]).isEmpty, "a check is an event")
        XCTAssertFalse(make([], [agent(s1)]).isEmpty, "an agent that never touched the knowledge base")
    }

    func testEventsInAnyOrderGiveTheSameReport() {
        let ordered = [
            search(-900, s1, "deploy", hits: ["a"]), open(-880, s1, "a"), grep(-860, s2, "x"), open(-840, s2, "b"),
            event(.write, -820, s1, slug: "c"), open(-800, s1, "INDEX"), search(-780, s2, "deploy", hits: []),
        ]
        let agents = [agent(s1, edits: 1, firstEdit: -850), agent(s2, last: -100, edits: 1, firstEdit: -870)]
        let expected = make(ordered, agents)
        XCTAssertEqual(make(ordered.reversed(), agents.reversed()), expected)
        XCTAssertEqual(make([ordered[3], ordered[0], ordered[6], ordered[2], ordered[5], ordered[1], ordered[4]], agents), expected)
        XCTAssertEqual(expected.agents.map(\.readBeforeFirstEdit), [true, false])
    }

    // MARK: Performance proof (contract.md → Performance)

    /// A report over 100,000 events and 500 agents builds in under 250 ms.
    func testAReportOver100000EventsAnd500AgentsBuildsInUnder250ms() {
        var generator = SplitMix(seed: 42)
        let sessions = (0..<500).map { _ in UUID() }
        let slugs = (0..<300).map { "document-\($0)" }
        let queries = (0..<2_000).map { "how does \($0 % 400) work in area \($0)" }
        let span = 30 * day
        var events: [KnowledgeUsageEvent] = []
        events.reserveCapacity(100_000)
        for i in 0..<100_000 {
            let at = -span + span * Double(i) / 100_000
            let session = sessions[Int(generator.next() % 500)]
            switch generator.next() % 10 {
            case 0...3:
                let hits = (0..<Int(generator.next() % 6)).map { _ in slugs[Int(generator.next() % 300)] }
                events.append(event(.search, at, session, query: queries[Int(generator.next() % 2_000)], hits: hits, hitCount: hits.count, agent: "worker"))
            case 4:
                events.append(event(.search, at, session, query: "pattern.*\(generator.next() % 500)", source: .file))
            case 5...7:
                events.append(event(.open, at, session, slug: generator.next() % 20 == 0 ? "INDEX" : slugs[Int(generator.next() % 300)], source: .file))
            case 8:
                events.append(event(.write, at, session, slug: slugs[Int(generator.next() % 300)], source: .shell))
            default:
                events.append(event(generator.next() % 2 == 0 ? .check : .index, at, session, source: .launch))
            }
        }
        let agents = sessions.enumerated().map { index, session in
            agent(session, "worker \(index)", first: -span, last: -Double(index), calls: 400, edits: index % 3 == 0 ? 0 : 12,
                  firstEdit: index % 3 == 0 ? nil : -span + Double(index) * 3_000)
        }
        let documents = slugs.prefix(280).map { (slug: $0, title: "Title of \($0)", area: "area") }

        // The thread's CPU time, the best of a few runs: what the build costs, whatever else the
        // machine is doing (a wall clock on a machine busy with other builds measures those).
        var best = Double.infinity, bestWall = Double.infinity
        var report = make([])
        for _ in 0..<5 {
            let wall = DispatchTime.now().uptimeNanoseconds
            let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            report = KnowledgeUsageReport.make(events: events, agents: agents, documents: documents, period: .days(30), now: now, calendar: utc)
            best = min(best, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1_000_000)
            bestWall = min(bestWall, Double(DispatchTime.now().uptimeNanoseconds - wall) / 1_000_000)
        }
        print(String(format: "kb-analytics perf: report over 100,000 events and 500 agents in %.1f ms of CPU (%.1f ms on the clock)", best, bestWall))
        XCTAssertLessThan(best, 250)

        // And it is the right report: nothing was skipped to be fast.
        XCTAssertEqual(report.agents.count, 500)
        XCTAssertEqual(report.documents.count, 300, "280 documents and 20 deleted ones with events")
        XCTAssertEqual(report.days.count, 30)
        let inPeriod = events.filter { $0.at >= today.addingTimeInterval(-29 * day) }
        XCTAssertEqual(report.totals.searches, inPeriod.filter { $0.kind == .search }.count)
        XCTAssertEqual(report.totals.opens, inPeriod.filter { $0.kind == .open }.count)
        XCTAssertEqual(report.days.reduce(0) { $0 + $1.opens }, report.totals.opens)
        XCTAssertEqual(report.agents.reduce(0) { $0 + $1.searches }, report.totals.searches)
        XCTAssertEqual(report.totals.agentsThatEditedCode, 333)
        XCTAssertGreaterThan(report.totals.agentsThatReadFirst, 0)
        XCTAssertLessThan(report.totals.agentsThatReadFirst, 333)
        XCTAssertTrue(report.searches.contains { !$0.openedAfter.isEmpty })
    }
}

/// A small seeded generator, so the fixture is the same on every run.
struct SplitMix {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
