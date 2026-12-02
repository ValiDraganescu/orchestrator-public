import XCTest
@testable import OrchestratorProjectDocs

final class KnowledgeUsageRecorderTests: XCTestCase {
    private let project = UUID()
    private let session = UUID()

    private func docs() -> DocsFixture {
        let f = DocsFixture(self)
        f.put("knowledge/a.md", knowledgeText("Alpha", area: "deploy"))
        f.put("knowledge/b.md", knowledgeText("Beta"))
        f.put("knowledge/INDEX.md", "# Index")
        return f
    }

    private func use(_ tool: String, _ path: String? = nil, pattern: String? = nil, command: String? = nil, cwd: String? = nil,
                     session: UUID? = nil, at: TimeInterval = 0) -> AgentToolUse {
        AgentToolUse(project: project, session: session ?? self.session, toolName: tool, filePath: path, pattern: pattern,
                     command: command, cwd: cwd, at: usageDate(at))
    }

    private func elapsedMilliseconds(_ work: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        work()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    // MARK: What is stored

    func testToolCallsBecomeEventsAndCountOnTheAgentsRow() async throws {
        let f = docs(), k = f.docs.path + "/knowledge"
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let recorder = KnowledgeUsageRecorder(database: db)

        recorder.toolUsed(use("Grep", k, pattern: "retry", at: 1), agent: "worker", docs: f.docs)
        recorder.toolUsed(use("Read", k + "/a.md", at: 2), agent: "worker", docs: f.docs)
        recorder.toolUsed(use("Bash", command: "cat knowledge/a.md knowledge/b.md && rg x knowledge", cwd: f.docs.path, at: 3), agent: "worker", docs: f.docs)
        recorder.toolUsed(use("Edit", "/Users/me/p/Sources/A.swift", at: 5), agent: "worker", docs: f.docs)
        recorder.toolUsed(use("Edit", "/Users/me/p/Sources/B.swift", at: 4), agent: "worker renamed", docs: f.docs)
        recorder.toolUsed(use("Write", k + "/b.md", at: 6), agent: "", docs: f.docs)
        recorder.toolUsed(use("Task", at: 7), agent: "", docs: f.docs)
        recorder.toolUsed(use("Bash", command: "swift build", cwd: "/Users/me/p", at: 8), agent: "", docs: f.docs)
        await recorder.flush()

        let events = try db.events(project: project, since: nil)
        XCTAssertEqual(events.map(\.kind), [.search, .open, .open, .open, .search, .write])
        XCTAssertEqual(events.map(\.source), [.file, .file, .shell, .shell, .shell, .file])
        XCTAssertEqual(events.map(\.slug), [nil, "a", "a", "b", nil, "b"])
        XCTAssertEqual(events.map(\.query), ["retry", nil, nil, nil, "rg x knowledge", nil])
        XCTAssertEqual(events.map(\.at), [1, 2, 3, 3, 3, 6].map(usageDate))
        XCTAssertEqual(Set(events.map(\.session)), [session])
        XCTAssertEqual(events.map(\.agent), ["worker", "worker", "worker", "worker", "worker", ""])
        XCTAssertTrue(events.allSatisfy { $0.hits.isEmpty && $0.hitCount == nil })

        XCTAssertEqual(try db.agents(project: project, since: nil), [AgentWorkRecord(
            project: project, session: session, agent: "worker renamed", firstSeen: usageDate(1), lastSeen: usageDate(8),
            toolCalls: 8, codeEdits: 2, firstCodeEditAt: usageDate(4)
        )])
    }

    func testRecordedEventsAreStoredAsGivenWithoutAnAgentRow() async throws {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let recorder = KnowledgeUsageRecorder(database: db)
        let before = Date()
        recorder.record(KnowledgeUsageEvent(project: project, session: session, agent: "w", kind: .search, source: .tool,
                                            query: "limits", hits: ["a"], hitCount: 1))
        recorder.record(KnowledgeUsageEvent(project: project, session: nil, kind: .check, source: .tool))
        recorder.record(KnowledgeUsageEvent(project: project, session: session, kind: .index, source: .launch, hitCount: 2))
        await recorder.flush()
        let events = try db.events(project: project, since: nil)
        XCTAssertEqual(events.map(\.kind), [.search, .check, .index])
        XCTAssertEqual(events.first?.hits, ["a"])
        XCTAssertTrue(events.allSatisfy { $0.at >= before.addingTimeInterval(-1) && $0.at <= Date() }, "`at` defaults to now")
        XCTAssertEqual(try db.agents(project: project, since: nil), [])
    }

    func testTheReportReadsWhatWasJustRecordedAndTheDocumentsFromTheFolder() async throws {
        let f = docs(), k = f.docs.path + "/knowledge"
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let recorder = KnowledgeUsageRecorder(database: db)
        let now = Date()
        recorder.record(KnowledgeUsageEvent(at: now.addingTimeInterval(-60), project: project, session: session, agent: "w", kind: .search, source: .tool,
                                            query: "alpha", hits: ["a"], hitCount: 1))
        recorder.toolUsed(AgentToolUse(project: project, session: session, toolName: "Read", filePath: k + "/a.md", at: now.addingTimeInterval(-50)), agent: "w", docs: f.docs)
        recorder.toolUsed(AgentToolUse(project: project, session: session, toolName: "Edit", filePath: "/p/A.swift", at: now.addingTimeInterval(-40)), agent: "w", docs: f.docs)
        // No flush: the report stores what is pending first.
        let report = await recorder.report(project: project, docs: f.docs, period: .days(7), now: now)

        XCTAssertFalse(report.isEmpty)
        XCTAssertEqual([report.totals.searches, report.totals.opens, report.totals.agentsThatEditedCode, report.totals.agentsThatReadFirst], [1, 1, 1, 1])
        XCTAssertEqual(report.documents.map(\.slug), ["a", "b"])
        XCTAssertEqual(report.documents.map(\.title), ["Alpha", "Beta"])
        XCTAssertEqual(report.documents.map(\.area), ["deploy", "dev"])
        XCTAssertEqual(report.documents.map(\.opens), [1, 0])
        XCTAssertEqual(report.searches.map(\.openedAfter), [["a"]])
        XCTAssertEqual(report.agents.map(\.readBeforeFirstEdit), [true])
        XCTAssertEqual(report.days.count, 7)

        let other = await recorder.report(project: UUID(), docs: f.docs, period: .all, now: now)
        XCTAssertTrue(other.isEmpty)
        XCTAssertEqual(other.documents.map(\.slug), ["a", "b"], "every document, opened or not")
    }

    func testAnAgentsLaunchAndFirstReadOlderThanThePeriodStillCount() async throws {
        let f = docs(), k = f.docs.path + "/knowledge"
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let recorder = KnowledgeUsageRecorder(database: db)
        let now = Date(), day: TimeInterval = 86_400
        // Launched and read ten days ago, edited nine days ago, still working today.
        recorder.record(KnowledgeUsageEvent(at: now.addingTimeInterval(-10 * day - 300), project: project, session: session, kind: .index, source: .launch, hitCount: 2))
        recorder.toolUsed(AgentToolUse(project: project, session: session, toolName: "Read", filePath: k + "/a.md", at: now.addingTimeInterval(-10 * day)), agent: "old", docs: f.docs)
        recorder.toolUsed(AgentToolUse(project: project, session: session, toolName: "Edit", filePath: "/p/A.swift", at: now.addingTimeInterval(-9 * day)), agent: "old", docs: f.docs)
        recorder.toolUsed(AgentToolUse(project: project, session: session, toolName: "Edit", filePath: "/p/A.swift", at: now.addingTimeInterval(-60)), agent: "old", docs: f.docs)

        let report = await recorder.report(project: project, docs: f.docs, period: .days(7), now: now)
        XCTAssertEqual(report.agents.map(\.agent), ["old"])
        XCTAssertEqual(report.agents.map(\.readBeforeFirstEdit), [true])
        XCTAssertEqual(report.agents.map(\.startedWithIndex), [true])
        XCTAssertEqual([report.totals.opens, report.totals.agentsThatReadFirst, report.totals.agentsStartedWithIndex], [0, 1, 1], "the old open is not in the period's counts")
        XCTAssertEqual(report.agents.first?.opened, [])
    }

    @MainActor
    /// The period's edges, through the database and the recorder as the page reads them:
    /// an event one second after a midnight belongs to the new day, one second before to
    /// the old one, and the second before the period's first midnight is not in the report.
    func testEventsAroundMidnightLandOnTheRightSideOfThePeriodAndTheDay() async throws {
        let f = docs()
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let recorder = KnowledgeUsageRecorder(database: db)
        let calendar = Calendar.current
        let now = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        let today = calendar.startOfDay(for: now)
        let start = try XCTUnwrap(KnowledgeUsageReport.Period.days(7).start(now: now))
        XCTAssertEqual(start, calendar.date(byAdding: .day, value: -6, to: today))

        func open(_ at: Date, _ slug: String) {
            recorder.record(KnowledgeUsageEvent(at: at, project: project, session: session, agent: "w", kind: .open, source: .tool, slug: slug))
        }
        open(start.addingTimeInterval(-1), "a")      // the second before the period
        open(start, "a")                             // its first second
        open(start.addingTimeInterval(1), "b")
        open(today.addingTimeInterval(-1), "a")      // yesterday's last second
        open(today.addingTimeInterval(1), "b")       // just after midnight
        await recorder.flush()

        let week = await recorder.report(project: project, docs: f.docs, period: .days(7), now: now)
        XCTAssertEqual(week.totals.opens, 4, "the second before the period is left out")
        XCTAssertEqual(week.days.map(\.opens), [2, 0, 0, 0, 0, 1, 1])
        XCTAssertEqual(week.days.last?.day, today)
        let one = await recorder.report(project: project, docs: f.docs, period: .days(1), now: now)
        XCTAssertEqual(one.days.map(\.opens), [1], "today is only what came after midnight")
        XCTAssertEqual(one.documents.first { $0.slug == "b" }?.opens, 1)
        XCTAssertEqual(one.documents.first { $0.slug == "a" }?.opens, 0)
        let all = await recorder.report(project: project, docs: f.docs, period: .all, now: now)
        XCTAssertEqual(all.totals.opens, 5)
        XCTAssertEqual(all.days.count, 8)
        XCTAssertEqual(all.days.first?.opens, 1)
    }

    func testAReportAskedFromMainIsReadAndBuiltOffMain() async throws {
        let f = docs()
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let onMain = UsageCounter(), offMain = UsageCounter()
        db.willWrite = { if Thread.isMainThread { onMain.add() } else { offMain.add() } }
        let recorder = KnowledgeUsageRecorder(database: db)
        recorder.toolUsed(use("Read", f.docs.path + "/knowledge/a.md"), agent: "w", docs: f.docs)
        // Main is busy for the whole read: the report still gets made.
        let made = expectation(description: "report made while main is blocked")
        let box = ReportBox()
        Task.detached {
            box.report = await recorder.report(project: self.project, docs: f.docs, period: .all, now: Date())
            made.fulfill()
        }
        XCTAssertEqual(XCTWaiter().wait(for: [made], timeout: 10), .completed)
        XCTAssertEqual(box.report?.totals.opens, 1)
        XCTAssertEqual([onMain.value, offMain.value], [0, 1])
    }

    // MARK: Batching

    func testNothingIsWrittenBeforeTheIntervalAndOneBatchAfterIt() async throws {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let recorder = KnowledgeUsageRecorder(database: db, interval: 0.3)
        for i in 0..<100 { recorder.toolUsed(use("Task", at: Double(i)), agent: "w", docs: nil) }
        XCTAssertEqual(db.writeTransactions, 0)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(db.writeTransactions, 0, "still inside the interval")
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(db.writeTransactions, 1, "stored by its own timer, with no flush")
        XCTAssertEqual(try db.agents(project: project, since: nil).map(\.toolCalls), [100])
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(db.writeTransactions, 1, "idle: no timer, no write")
    }

    func testAFlushStoresNowAndTheOldTimerDoesNotWriteEarly() async throws {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let recorder = KnowledgeUsageRecorder(database: db, interval: 0.6)
        recorder.toolUsed(use("Task"), agent: "w", docs: nil)          // arms a timer for +0.6 s
        await recorder.flush()
        XCTAssertEqual(db.writeTransactions, 1)
        await recorder.flush()
        XCTAssertEqual(db.writeTransactions, 1, "nothing pending, nothing written")
        try await Task.sleep(nanoseconds: 400_000_000)
        recorder.toolUsed(use("Task"), agent: "w", docs: nil)          // at +0.4 s: its own timer, for +1.0 s
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(db.writeTransactions, 1, "the first timer (+0.6 s) belongs to a stored batch")
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(db.writeTransactions, 2)
    }

    func testAFailedWriteIsDroppedAndLaterOnesWork() async throws {
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let recorder = KnowledgeUsageRecorder(database: db)
        struct Full: Error {}
        db.willWrite = { throw Full() }
        recorder.record(KnowledgeUsageEvent(at: usageDate(1), project: project, session: session, kind: .open, source: .tool, slug: "lost"))
        recorder.toolUsed(use("Task"), agent: "w", docs: nil)
        await recorder.flush()
        db.willWrite = nil
        recorder.record(KnowledgeUsageEvent(at: usageDate(2), project: project, session: session, kind: .open, source: .tool, slug: "kept"))
        await recorder.flush()
        XCTAssertEqual(try db.events(project: project, since: nil).map(\.slug), ["kept"])
        XCTAssertEqual(try db.agents(project: project, since: nil), [])
    }

    // MARK: Performance proofs (contract.md → Performance)

    /// `toolUsed` and `record` only enqueue: 10,000 calls return in under 200 ms in total while
    /// the recorder's queue is blocked and every database write is slow.
    func testTenThousandToolCallsReturnInUnder200msWithASlowDatabase() async throws {
        let f = docs(), k = f.docs.path + "/knowledge"
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        db.willWrite = { Thread.sleep(forTimeInterval: 0.25) }
        let queue = DispatchQueue(label: "kb-analytics.slow")
        // A tiny interval, so stores really run (slowly) while the calls come in.
        let recorder = KnowledgeUsageRecorder(database: db, interval: 0.001, queue: queue)
        queue.async { Thread.sleep(forTimeInterval: 0.3) }

        let uses: [AgentToolUse] = (0..<10_000).map { i in
            switch i % 4 {
            case 0: return use("Read", k + "/a.md", at: Double(i))
            case 1: return use("Edit", "/Users/me/p/Sources/F\(i).swift", at: Double(i))
            case 2: return use("Bash", command: "cat knowledge/a.md | rg x knowledge", cwd: f.docs.path, at: Double(i))
            default: return use("Task", at: Double(i))
            }
        }
        let event = KnowledgeUsageEvent(at: usageDate(0), project: project, session: session, kind: .search, source: .tool, query: "q", hits: ["a"], hitCount: 1)
        let docsFolder = f.docs

        let tools = elapsedMilliseconds { for one in uses { recorder.toolUsed(one, agent: "worker", docs: docsFolder) } }
        let records = elapsedMilliseconds { for _ in 0..<10_000 { recorder.record(event) } }
        print(String(format: "kb-analytics perf: 10,000 toolUsed in %.2f ms (%.2f µs each); 10,000 record in %.2f ms", tools, tools / 10, records))
        XCTAssertLessThan(tools, 200, "toolUsed must only enqueue")
        XCTAssertLessThan(records, 200, "record must only enqueue")

        await recorder.flush()
        XCTAssertEqual(try db.agents(project: project, since: nil).map(\.toolCalls), [10_000], "nothing was dropped")
        XCTAssertEqual(try db.events(project: project, since: nil).count, 2_500 + 2_500 * 2 + 10_000)
    }

    /// Agent counters are batched: 10,000 tool calls are one write transaction.
    func testTenThousandToolCallsAreOneWriteTransaction() async throws {
        let f = docs(), k = f.docs.path + "/knowledge"
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let recorder = KnowledgeUsageRecorder(database: db)   // the app's 5 s interval
        let sessions = (0..<8).map { _ in UUID() }
        for i in 0..<10_000 {
            let who = sessions[i % sessions.count]
            switch i % 5 {
            case 0: recorder.toolUsed(use("Read", k + "/a.md", session: who, at: Double(i)), agent: "w\(i % 8)", docs: f.docs)
            case 1: recorder.toolUsed(use("Edit", "/Users/me/p/Sources/F.swift", session: who, at: Double(i)), agent: "w\(i % 8)", docs: f.docs)
            default: recorder.toolUsed(use("Task", session: who, at: Double(i)), agent: "w\(i % 8)", docs: f.docs)
            }
        }
        XCTAssertEqual(db.writeTransactions, 0, "nothing is written per call")
        await recorder.flush()
        XCTAssertEqual(db.writeTransactions, 1)
        print("kb-analytics perf: 10,000 tool calls → \(db.writeTransactions) write transaction")

        let agents = try db.agents(project: project, since: nil)
        XCTAssertEqual(agents.count, 8)
        XCTAssertEqual(agents.reduce(0) { $0 + $1.toolCalls }, 10_000)
        XCTAssertEqual(agents.reduce(0) { $0 + $1.codeEdits }, 2_000)
        XCTAssertEqual(try db.events(project: project, since: nil).count, 2_000)
    }

    /// Classification runs on the recorder's queue, never on the caller's thread.
    func testClassificationRunsOnTheRecordersQueue() async throws {
        let f = docs()
        let db = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        let queue = DispatchQueue(label: "kb-analytics.classify")
        let key = DispatchSpecificKey<Bool>()
        queue.setSpecific(key: key, value: true)
        let onQueue = UsageCounter(), offQueue = UsageCounter()
        let resolver = KnowledgeUsageClassifier.Resolver { path in
            if DispatchQueue.getSpecific(key: key) == true { onQueue.add() } else { offQueue.add() }
            return KnowledgeUsageClassifier.Resolver.realPath(path)
        }
        let recorder = KnowledgeUsageRecorder(database: db, interval: 5, queue: queue, classifier: resolver)
        for i in 0..<50 { recorder.toolUsed(use("Read", f.docs.path + "/knowledge/a.md", at: Double(i)), agent: "w", docs: f.docs) }
        XCTAssertEqual(onQueue.value + offQueue.value, 0, "no file-system call when the tool call is reported")
        await recorder.flush()
        XCTAssertEqual(offQueue.value, 0)
        XCTAssertEqual(onQueue.value, 52, "the docs folder once (2), then one per path under it")
    }
}

final class ReportBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: KnowledgeUsageReport?
    var report: KnowledgeUsageReport? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
