import Foundation
import os

/// The one object the app and the `docs_*` handlers call to record knowledge base use.
///
/// `record` and `toolUsed` take a lock, append to an array and return: no file system, no
/// SQLite, no classification on the caller's thread. Everything else runs on the recorder's
/// serial queue: what arrived is classified, added up per agent and stored in ONE
/// transaction, at most once per `interval` (5 s), plus once on `flush()` and before a
/// report. Nothing arrives, nothing runs: there is no repeating timer. A failed write is
/// logged once and its batch dropped; no call throws or fails.
public final class KnowledgeUsageRecorder: @unchecked Sendable {
    private enum Pending {
        case event(KnowledgeUsageEvent)
        case tool(AgentToolUse, agent: String, docs: URL?)
        case nudge(HomeworkNudgeRecord)
        case settle(HomeworkNudgeSettle)
    }

    private struct AgentKey: Hashable {
        let project: UUID
        let session: UUID
    }

    private static let log = Logger(subsystem: "com.orchestrator.project-docs", category: "kb-analytics")

    private let database: KnowledgeUsageDatabase
    private let queue: DispatchQueue
    private let interval: TimeInterval
    private let classifier: KnowledgeUsageClassifier.Resolver

    // Under `lock`, which is never held across I/O. An unfair lock, not an `NSLock`: main
    // takes it once per tool call and the utility queue takes it to pick up the batch, and
    // an unfair lock lends the waiter's priority to its holder, so main never waits behind
    // a utility thread the scheduler has set aside.
    private let lock = OSAllocatedUnfairLock()
    private var pending: [Pending] = []
    /// The batch the armed timer belongs to; a timer of an already stored batch does nothing.
    private var generation = 0
    private var armed = false

    // On `queue` only.
    private var loggedFailure = false

    public convenience init(database: KnowledgeUsageDatabase) {
        self.init(database: database, interval: 5)
    }

    /// Tests: a short `interval`, their own `queue` (to block it), a counting `classifier`.
    init(database: KnowledgeUsageDatabase, interval: TimeInterval,
         queue: DispatchQueue = DispatchQueue(label: "com.orchestrator.kb-analytics", qos: .utility),
         classifier: KnowledgeUsageClassifier.Resolver = .shared) {
        self.database = database
        self.interval = interval
        self.queue = queue
        self.classifier = classifier
    }

    // MARK: Recording (any thread; enqueue only)

    /// A docs_* tool call (source .tool). `at` defaults to now.
    public func record(_ event: KnowledgeUsageEvent) {
        enqueue(.event(event))
    }

    /// A PostToolUse hook: classifies, stores the knowledge events it made (a Bash command can
    /// make several), and always counts the call on the agent's row.
    public func toolUsed(_ use: AgentToolUse, agent: String, docs: URL?) {
        enqueue(.tool(use, agent: agent, docs: docs))
    }

    /// A homework nudge (`HomeworkChecker`), stored with the next batch.
    public func recordNudge(_ nudge: HomeworkNudgeRecord) {
        enqueue(.nudge(nudge))
    }

    /// A terminal's conversation ended (`HomeworkReads` cleared its list): its nudges keep what
    /// the list held, stored with the next batch.
    func settleNudges(_ settle: HomeworkNudgeSettle) {
        enqueue(.settle(settle))
    }

    private func enqueue(_ item: Pending) {
        lock.lock()
        pending.append(item)
        let arm = !armed
        armed = true
        let batch = generation
        lock.unlock()
        guard arm else { return }
        queue.asyncAfter(deadline: .now() + interval) { [weak self] in
            self?.store(timerOf: batch)
        }
    }

    // MARK: Reading

    /// The report for the Analytics page and docs_kb_usage. Reads off the caller's thread.
    public func report(project: UUID, docs: URL, period: KnowledgeUsageReport.Period, now: Date) async -> KnowledgeUsageReport {
        await withCheckedContinuation { continuation in
            queue.async {
                // What is pending is stored first, then the rows are read: both on the recorder's queue.
                self.store(timerOf: nil)
                let since = period.start(now: now)
                var events: [KnowledgeUsageEvent] = [], agents: [AgentWorkRecord] = []
                do {
                    agents = try self.database.agents(project: project, since: since)
                    // "Read first" looks at what an agent did before its first code edit, which
                    // can be before the period: read back to the earliest agent on show.
                    let from = since.map { since in agents.map(\.firstSeen).min().map { min($0, since) } ?? since }
                    events = try self.database.events(project: project, since: from)
                    // An agent's launch is older than its first tool call: its `index` event too.
                    if let from { events.insert(contentsOf: try self.database.indexEvents(project: project, before: from), at: 0) }
                } catch {
                    self.logOnce("read", error)
                    (events, agents) = ([], [])
                }
                // The documents list (file reads) and the report are made on a global queue, so
                // a long report holds up neither the caller nor the next store.
                let rows = (events: events, agents: agents)
                DispatchQueue.global(qos: .userInitiated).async {
                    let documents = KnowledgeBase(docs: docs).documents().map { (slug: $0.slug, title: $0.title, area: $0.area) }
                    continuation.resume(returning: KnowledgeUsageReport.make(
                        events: rows.events, agents: rows.agents, documents: documents, period: period, now: now
                    ))
                }
            }
        }
    }

    /// A project's nudges, latest first (`HomeworkNudgeReport` adds what was read after them).
    /// Reads on the recorder's queue after storing what is pending.
    public func nudges(project: UUID, session: UUID? = nil, since: Date? = nil) async -> [HomeworkNudgeRecord] {
        await withCheckedContinuation { continuation in
            queue.async {
                self.store(timerOf: nil)
                do {
                    continuation.resume(returning: try self.database.nudges(project: project, session: session, since: since))
                } catch {
                    self.logOnce("read nudges", error)
                    continuation.resume(returning: [])
                }
            }
        }
    }

    /// Waits until everything recorded so far is stored (tests).
    public func flush() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.store(timerOf: nil)
                continuation.resume()
            }
        }
    }

    // MARK: Storing (on `queue`)

    /// Stores what is pending in one transaction. `timerOf`: the batch a timer was armed for;
    /// nil for `flush()` and a report, which always store.
    private func store(timerOf batch: Int?) {
        lock.lock()
        if let batch, batch != generation {
            lock.unlock()
            return
        }
        let items = pending
        pending = []
        generation += 1
        armed = false
        lock.unlock()
        guard !items.isEmpty else { return }

        var events: [KnowledgeUsageEvent] = []
        var agents: [AgentKey: AgentToolCalls] = [:]
        var nudges: [HomeworkNudgeRecord] = []
        var settles: [HomeworkNudgeSettle] = []
        for item in items {
            switch item {
            case .event(let event):
                events.append(event)
            case .nudge(let nudge):
                nudges.append(nudge)
            case .settle(let settle):
                settles.append(settle)
            case .tool(let use, let agent, let docs):
                let outcome = classifier.classify(use, docs: docs)
                if case .events(let found) = outcome {
                    for one in found {
                        events.append(KnowledgeUsageEvent(
                            at: use.at, project: use.project, session: use.session, agent: agent,
                            kind: one.kind, source: one.source, slug: one.slug, query: one.query
                        ))
                    }
                }
                let isCodeEdit = outcome == .codeEdit
                let key = AgentKey(project: use.project, session: use.session)
                if var row = agents[key] {
                    if !agent.isEmpty { row.agent = agent }
                    row.firstSeen = min(row.firstSeen, use.at)
                    row.lastSeen = max(row.lastSeen, use.at)
                    row.toolCalls += 1
                    if isCodeEdit {
                        row.codeEdits += 1
                        row.firstCodeEditAt = row.firstCodeEditAt.map { min($0, use.at) } ?? use.at
                    }
                    agents[key] = row
                } else {
                    agents[key] = AgentToolCalls(
                        project: use.project, session: use.session, agent: agent, firstSeen: use.at, lastSeen: use.at,
                        toolCalls: 1, codeEdits: isCodeEdit ? 1 : 0, firstCodeEditAt: isCodeEdit ? use.at : nil
                    )
                }
            }
        }
        do {
            try database.write(events: events, agents: Array(agents.values), nudges: nudges, settles: settles)
        } catch {
            logOnce("write", error)
        }
    }

    private func logOnce(_ what: String, _ error: Error) {
        guard !loggedFailure else { return }
        loggedFailure = true
        Self.log.error("kb-analytics \(what, privacy: .public) failed; this and later failures are dropped: \(error.localizedDescription, privacy: .public)")
    }
}
