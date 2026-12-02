import Foundation
import OrchestratorCore

/// One readiness check of a connection for captures (shown in Findings
/// with a "Copy request" for whoever runs the server).
public struct ReadinessCheck: Hashable, Sendable, Identifiable {
    public enum Level: String, Sendable { case ok, warning, blocking }
    public var id: String
    public var title: String
    public var level: Level
    public var detail: String?
    /// Copyable text asking the server's owner to change something; nil
    /// when nothing is needed.
    public var request: String?

    public init(id: String, title: String, level: Level, detail: String? = nil, request: String? = nil) {
        self.id = id
        self.title = title
        self.level = level
        self.detail = detail
        self.request = request
    }
}

/// The copy formats of a finding.
public enum FindingCopyFormat: String, CaseIterable, Sendable {
    case markdown
    case issue
    case agentPrompt
    case oneLine

    public var title: String {
        switch self {
        case .markdown: return "Markdown"
        case .issue: return "Issue"
        case .agentPrompt: return "Agent prompt"
        case .oneLine: return "One line"
        }
    }
}

// Captures and findings (`Findings/`). A capture's lifecycle:
// `startCapture` (readiness + the first reading) → `CaptureRunner` loop
// (hourly readings, partial analysis after each) → `completeCapture`
// (final reading, analysis, `finished`; a weekly repeat schedules the
// next). Every Postgres read goes through `executeReadOnly` on the
// background session, one at a time per connection.
extension DatabaseExplorerStore {
    // MARK: - Public API

    /// Starts a capture of `window` on a connection (readings at start,
    /// hourly while the app runs, and at the end), publishing it in
    /// `captures`. Throws when the connection isn't ready.
    public func startCapture(connectionID: UUID, window: TimeInterval, repeatWeekly: Bool) async throws -> Capture {
        guard let connection = connection(connectionID) else { throw DatabaseClientError("Unknown connection.") }
        guard window >= CaptureRunner.minimumWindow else { throw DatabaseClientError("A capture needs a window of at least a minute.") }
        load(projectID: connection.projectID)
        if let active = activeCapture(connectionID: connectionID) {
            throw DatabaseClientError("A capture is already running on \(connection.name) (until \(Self.timeFormatter.string(from: active.endsAt))).")
        }
        let profile: ServerProfile
        do {
            profile = try await serverProfile(connectionID)
        } catch {
            throw DatabaseClientError("Can't start a capture on \(connection.name): \(error.localizedDescription)")
        }
        let runner = CaptureRunner.shared(for: self)
        let now = CaptureRunner.now()
        var capture = Capture(projectID: connection.projectID, connectionID: connectionID, mode: profile.captureMode, startedAt: now,
                              endsAt: now.addingTimeInterval(window), repeatsWeekly: repeatWeekly ? true : nil)
        if capture.mode == .sampling { runner.samplers[capture.id] = ActivitySampler() }
        let reading = try await takeReading(capture, profile: profile)
        try repository?.addReading(reading, captureID: capture.id)
        capture.readings = 1
        capture.message = capture.mode == .sampling
            ? "Sampling pg_stat_activity once a second (pg_stat_statements is off): partial, and the app must stay awake." : nil
        saveCapture(capture)
        runner.lastReadingAt[capture.id] = reading.takenAt
        runner.start(capture)
        return capture
    }

    /// Stops a running capture; `analyze` takes a final reading and
    /// produces findings from what was read so far.
    public func stopCapture(_ captureID: UUID, analyze: Bool) {
        Task { await completeCapture(captureID, analyze: analyze, stoppedEarly: true) }
    }

    /// Restarts the schedule of every capture left running by the last
    /// run of the app (missed hours are counted; an overdue one finishes
    /// now). Called once at launch.
    public func resumeCaptures() {
        guard let running = try? repository?.runningCaptures() else { return }
        let runner = CaptureRunner.shared(for: self)
        for capture in running {
            load(projectID: capture.projectID)
            let readings = (try? repository?.readings(captureID: capture.id)) ?? []
            if let last = readings.last {
                runner.lastReadingAt[capture.id] = last.takenAt
                if capture.mode == .sampling { runner.samplers[capture.id] = ActivitySampler(seed: last.statements) }
            }
            var texts = Set<StatementKey>()
            for r in readings { for s in r.statements where !s.query.isEmpty { texts.insert(StatementKey(s)) } }
            runner.storedTexts[capture.id] = texts
            runner.start(capture)
        }
    }

    public func readiness(connectionID: UUID) async -> [ReadinessCheck] {
        guard let connection = connection(connectionID) else {
            return [ReadinessCheck(id: "connection", title: "Unknown connection", level: .blocking)]
        }
        var checks: [ReadinessCheck]
        do {
            checks = Readiness.checks(try await serverProfile(connectionID), connection: connection, now: CaptureRunner.now())
        } catch {
            checks = [Readiness.unreachable(error)]
        }
        if let active = activeCapture(connectionID: connectionID) {
            checks.insert(ReadinessCheck(id: "running", title: "A capture is already running", level: .blocking,
                                         detail: "Until \(Self.timeFormatter.string(from: active.endsAt)); stop it first."), at: 0)
        }
        return checks
    }

    /// Structural checks (no capture needed): duplicate / missing-FK
    /// indexes, stale statistics, bloat estimates.
    public func runStructuralChecks(connectionID: UUID) async {
        do {
            _ = try await structuralFindings(connectionID: connectionID)
        } catch {
            Log.info("databases: structural checks failed: \(error.localizedDescription)")
        }
    }

    /// `runStructuralChecks`, returning the connection's findings after the
    /// run (or throwing why it couldn't read the server).
    @discardableResult
    public func structuralFindings(connectionID: UUID) async throws -> [DatabaseFinding] {
        guard let connection = connection(connectionID) else { throw DatabaseClientError("Unknown connection.") }
        load(projectID: connection.projectID)
        let profile = try await serverProfile(connectionID)
        let schemas = connection.schemas
        let run = try await readOnly(connectionID, ReadingQueries.tablesSQL(schemas: schemas) + ";\n" + ReadingQueries.indexesSQL(schemas: schemas))
        guard run.statements.count == 2 else { throw DatabaseClientError("Unexpected answer reading table statistics.") }
        let catalog = try? await catalogSnapshot(connectionID, profile: profile)
        let input = FindingsInput(projectID: connection.projectID, connectionID: connectionID,
                                  tables: ReadingQueries.parseTables(run.statements[0]), indexes: ReadingQueries.parseIndexes(run.statements[1]),
                                  catalog: catalog, profile: profile,
                                  seenOn: ServerProfile.seenOnLabel(connection, isReplica: profile.isReplica), now: CaptureRunner.now())
        let produced = FindingsAnalysis.structural(input) + ReadinessFindings.findings(input)
        record(produced, connection: connection, scope: .structural)
        return (findings[connection.projectID] ?? []).filter { $0.connectionID == connectionID }
    }

    public func setFindingAside(_ finding: DatabaseFinding, reason: String) {
        var f = currentFinding(finding)
        f.status = .setAside
        f.asideReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        try? repository?.upsert(f)
        loadFindings(projectID: f.projectID)
    }

    /// Puts a set-aside finding back in the list.
    public func reopenFinding(_ finding: DatabaseFinding) {
        var f = currentFinding(finding)
        guard f.status == .setAside else { return }
        f.status = .open
        f.asideReason = nil
        try? repository?.upsert(f)
        loadFindings(projectID: f.projectID)
    }

    /// The finding as text in one of the copy formats.
    public nonisolated static func format(_ finding: DatabaseFinding, as format: FindingCopyFormat, connectionName: String) -> String {
        FindingFormatter.format(finding, as: format, connectionName: connectionName)
    }

    /// Several findings as one paste (Copy all), most severe first.
    public nonisolated static func formatAll(_ findings: [DatabaseFinding], as format: FindingCopyFormat, connectionName: String) -> String {
        FindingFormatter.formatAll(findings, as: format, connectionName: connectionName)
    }

    /// The running (or scheduled) capture of a connection, if any.
    public func runningCapture(connectionID: UUID) -> Capture? {
        guard let c = connection(connectionID) else { return nil }
        load(projectID: c.projectID)
        return captures[c.projectID]?.first { $0.connectionID == connectionID && $0.status == .running }
    }

    /// A connection's findings, most severe first (`.gone` ones last).
    public func findings(connectionID: UUID) -> [DatabaseFinding] {
        guard let c = connection(connectionID) else { return [] }
        load(projectID: c.projectID)
        return (findings[c.projectID] ?? []).filter { $0.connectionID == connectionID }
    }

    // MARK: - Loading

    func loadFindings(projectID: UUID) {
        let all = (try? repository?.findings(projectID: projectID)) ?? []
        findings[projectID] = all.sorted { a, b in
            if (a.status == .gone) != (b.status == .gone) { return b.status == .gone }
            if a.severity != b.severity { return a.severity < b.severity }
            return a.id < b.id
        }
    }

    func loadCaptures(projectID: UUID) {
        captures[projectID] = (try? repository?.captures(projectID: projectID)) ?? []
    }

    // MARK: - Lifecycle (CaptureRunner calls these)

    func storedCapture(_ id: UUID) -> Capture? {
        for list in captures.values { if let c = list.first(where: { $0.id == id }) { return c } }
        return (try? repository?.runningCaptures())?.first { $0.id == id }
    }

    /// A weekly repeat whose start came: the first reading, or failed.
    func beginScheduledCapture(_ id: UUID) async {
        guard var capture = storedCapture(id), capture.isScheduled else { return }
        let runner = CaptureRunner.shared(for: self)
        if let other = activeCapture(connectionID: capture.connectionID), other.id != id {
            // Another capture took the slot: try again next week.
            let start = CaptureSchedule.nextWeekly(after: capture.startedAt, now: CaptureRunner.now())
            capture.endsAt = start.addingTimeInterval(capture.endsAt.timeIntervalSince(capture.startedAt))
            capture.startedAt = start
            capture.message = "Moved a week: another capture was running at its start."
            saveCapture(capture)
            return
        }
        do {
            let profile = try await serverProfile(capture.connectionID)
            capture.mode = profile.captureMode
            if capture.mode == .sampling { runner.samplers[id] = ActivitySampler() }
            let reading = try await takeReading(capture, profile: profile)
            guard var fresh = storedCapture(id), fresh.isScheduled else { return }
            try repository?.addReading(reading, captureID: id)
            fresh.mode = capture.mode
            fresh.readings = 1
            fresh.message = nil
            saveCapture(fresh)
            runner.lastReadingAt[id] = reading.takenAt
            if fresh.mode == .sampling { runner.startSampling(fresh) }
        } catch {
            capture.status = .failed
            capture.finishedAt = CaptureRunner.now()
            capture.message = "Couldn't start: \(error.localizedDescription)"
            saveCapture(capture)
            runner.forget(id)
            scheduleRepeat(of: capture)
        }
    }

    func takeHourlyReading(_ id: UUID) async {
        guard let capture = storedCapture(id), capture.status == .running else { return }
        let runner = CaptureRunner.shared(for: self)
        do {
            let profile = try await serverProfile(capture.connectionID)
            let reading = try await takeReading(capture, profile: profile)
            guard var fresh = storedCapture(id), fresh.status == .running, !runner.finishing.contains(id) else { return }
            try repository?.addReading(reading, captureID: id)
            let last = runner.lastReadingAt[id] ?? fresh.startedAt
            fresh.missedReadings += CaptureSchedule.missed(start: fresh.startedAt, end: fresh.endsAt, last: last, now: reading.takenAt,
                                                           hour: CaptureRunner.hour, final: false)
            fresh.readings += 1
            if fresh.message?.hasPrefix("Last reading failed") == true { fresh.message = nil }
            runner.lastReadingAt[id] = reading.takenAt
            runner.retryAt[id] = nil
            saveCapture(fresh)
            await analyze(id, final: false)
        } catch {
            guard var fresh = storedCapture(id), fresh.status == .running else { return }
            fresh.message = "Last reading failed at \(Self.timeFormatter.string(from: CaptureRunner.now())): \(error.localizedDescription)"
            runner.retryAt[id] = CaptureRunner.now().addingTimeInterval(CaptureRunner.retryDelay)
            saveCapture(fresh)
        }
    }

    /// Ends a capture. `analyze`: a final reading, then findings (finished;
    /// failed when there aren't two readings to compare). Otherwise
    /// cancelled, and a weekly series ends.
    func completeCapture(_ id: UUID, analyze shouldAnalyze: Bool, stoppedEarly: Bool) async {
        let runner = CaptureRunner.shared(for: self)
        guard let capture = storedCapture(id), capture.status == .running, !runner.finishing.contains(id) else { return }
        runner.finishing.insert(id)
        runner.stop(id)
        defer { runner.forget(id) }

        guard shouldAnalyze, !capture.isScheduled else {
            var c = capture
            c.status = .cancelled
            c.finishedAt = CaptureRunner.now()
            c.message = capture.isScheduled ? "Cancelled before it started." : "Cancelled."
            saveCapture(c)
            return
        }

        var c = capture
        var failure: String?
        do {
            let profile = try await serverProfile(capture.connectionID)
            let reading = try await takeReading(capture, profile: profile)
            try repository?.addReading(reading, captureID: id)
            let last = runner.lastReadingAt[id] ?? capture.startedAt
            c.missedReadings += CaptureSchedule.missed(start: c.startedAt, end: c.endsAt, last: last, now: reading.takenAt,
                                                       hour: CaptureRunner.hour, final: !stoppedEarly)
            c.readings += 1
        } catch {
            failure = "The final reading failed: \(error.localizedDescription)"
        }
        saveCapture(c)
        let compared = await analyze(id, final: true)
        guard var done = storedCapture(id) else { return }
        done.finishedAt = CaptureRunner.now()
        if compared {
            done.status = .finished
            done.message = [stoppedEarly ? "Stopped early." : nil, failure].compactMap { $0 }.joined(separator: " ").nilIfEmpty
        } else {
            done.status = .failed
            done.message = failure ?? "Not enough readings to compare (\(done.readings))."
        }
        saveCapture(done)
        scheduleRepeat(of: done)
    }

    /// Samples pg_stat_activity once for a sampling capture.
    func sampleActivity(captureID: UUID) async {
        guard let capture = storedCapture(captureID), capture.status == .running, !capture.isScheduled else { return }
        let runner = CaptureRunner.shared(for: self)
        guard let profile = try? await serverProfile(capture.connectionID, cached: true),
              let run = try? await readOnly(capture.connectionID, ActivitySampler.sql(profile)),
              let result = run.statements.last else { return }
        runner.samplers[captureID, default: ActivitySampler()].add(ActivitySampler.parse(result),
                                                                    intervalMs: CaptureRunner.samplingInterval * 1_000)
    }

    // MARK: - Reading the server

    /// Server facts; `cached` reuses the last profile of the connection
    /// (the sampler asks every second).
    func serverProfile(_ connectionID: UUID, cached: Bool = false) async throws -> ServerProfile {
        if cached, let p = Self.profileCache[connectionID] { return p }
        let run = try await readOnly(connectionID, ServerProfile.sql)
        guard let first = run.statements.last else { throw DatabaseClientError("No answer reading the server's settings.") }
        var counts: StatementResult?
        let probe = try ServerProfile.parse(first, statementsCount: nil)
        if probe.statementsExtensionVersion != nil, probe.statementsLibraryLoaded {
            counts = try? await readOnly(connectionID, ServerProfile.statementsCountSQL).statements.last
        }
        let profile = try ServerProfile.parse(first, statementsCount: counts)
        Self.profileCache[connectionID] = profile
        return profile
    }

    func takeReading(_ capture: Capture, profile: ServerProfile) async throws -> CaptureReading {
        let runner = CaptureRunner.shared(for: self)
        let schemas = connection(capture.connectionID)?.schemas ?? []
        let mode: Capture.Mode = capture.mode == .statements && profile.statementsReadable ? .statements : .sampling
        let run = try await readOnly(capture.connectionID, ReadingQueries.readingSQL(profile, mode: mode, schemas: schemas))
        var reading = try ReadingQueries.parseReading(run, mode: mode, takenAt: CaptureRunner.now(),
                                                      sampled: runner.samplers[capture.id]?.snapshot ?? [])
        var stored = runner.storedTexts[capture.id] ?? []
        ReadingQueries.compactTexts(&reading, alreadyStored: &stored)
        runner.storedTexts[capture.id] = stored
        return reading
    }

    func catalogSnapshot(_ connectionID: UUID, profile: ServerProfile) async throws -> CatalogSnapshot {
        let schemas = connection(connectionID)?.schemas ?? []
        return try CatalogSnapshot.parse(try await readOnly(connectionID, CatalogSnapshot.sql(profile, schemas: schemas)))
    }

    /// Plans of the hottest shapes (top 10 by time, ≥ 1% of it).
    func plans(for window: CaptureWindow, connectionID: UUID, profile: ServerProfile) async -> [Int64: QueryPlan] {
        var out: [Int64: QueryPlan] = [:]
        for s in window.statements.prefix(10) where window.share(s) >= 0.01 {
            guard let (sql, generic) = PlanReader.explainSQL(for: s.query, profile: profile),
                  let run = try? await readOnly(connectionID, sql),
                  let json = run.statements.last.flatMap({ ResultRows($0).string(0, 0) }),
                  let plan = PlanReader.parse(json: json, generic: generic) else { continue }
            out[s.queryID] = plan
        }
        return out
    }

    // MARK: - Analysis

    /// Analyzes a capture's readings so far and records the findings.
    /// Returns whether there were two readings to compare.
    @discardableResult
    func analyze(_ id: UUID, final: Bool) async -> Bool {
        guard var capture = storedCapture(id), let connection = connection(capture.connectionID) else { return false }
        let readings = (try? repository?.readings(captureID: id)) ?? []
        let window = CaptureDeltas.window(readings, start: capture.startedAt, end: capture.endsAt)
        let profile = try? await serverProfile(capture.connectionID)
        var catalog: CatalogSnapshot?
        if let profile { catalog = try? await catalogSnapshot(capture.connectionID, profile: profile) }
        var plans: [Int64: QueryPlan] = [:]
        if let window, let profile { plans = await self.plans(for: window, connectionID: capture.connectionID, profile: profile) }
        let latest = readings.last
        let input = FindingsInput(projectID: capture.projectID, connectionID: capture.connectionID, captureID: id, mode: capture.mode,
                                  window: window, tables: latest?.tables ?? [], indexes: latest?.indexes ?? [], catalog: catalog,
                                  profile: profile, plans: plans,
                                  seenOn: ServerProfile.seenOnLabel(connection, isReplica: profile?.isReplica), now: CaptureRunner.now())
        let hasPrevious = ((try? repository?.captures(projectID: capture.projectID, connectionID: capture.connectionID)) ?? [])
            .contains { $0.id != id && $0.status == .finished && $0.startedAt < capture.startedAt }
        // A capture without a window still reports what it can (structure),
        // but never marks query findings gone from nothing.
        record(FindingsAnalysis.run(input), connection: connection,
               scope: .capture(id: id, final: final && window != nil, hasPrevious: hasPrevious))
        if let window, var fresh = storedCapture(id) {
            fresh.summary = window.summary()
            capture = fresh
            saveCapture(capture)
        }
        return window != nil
    }

    private func record(_ produced: [DatabaseFinding], connection: DatabaseConnection, scope: FindingsLedger.Scope) {
        let existing = (try? repository?.findings(projectID: connection.projectID)) ?? []
        for f in FindingsLedger.merge(produced: produced, existing: existing, connectionID: connection.id, scope: scope,
                                      now: CaptureRunner.now()) {
            try? repository?.upsert(f)
        }
        loadFindings(projectID: connection.projectID)
    }

    // MARK: - Helpers

    private func readOnly(_ connectionID: UUID, _ sql: String) async throws -> QueryRun {
        try await CaptureRunner.shared(for: self).serialized(connectionID) { [weak self] in
            guard let self else { throw DatabaseClientError("The store is gone.") }
            return try await self.executeReadOnly(sql, on: connectionID, role: .background, rowLimit: nil)
        }
    }

    /// A capture taking readings now (a scheduled one doesn't count).
    private func activeCapture(connectionID: UUID) -> Capture? {
        guard let c = connection(connectionID) else { return nil }
        load(projectID: c.projectID)
        return captures[c.projectID]?.first { $0.connectionID == connectionID && $0.status == .running && !$0.isScheduled }
    }

    private func saveCapture(_ capture: Capture) {
        try? repository?.upsert(capture)
        loadCaptures(projectID: capture.projectID)
    }

    private func scheduleRepeat(of capture: Capture) {
        guard capture.repeatsWeekly == true, capture.status == .finished || capture.status == .failed else { return }
        let start = CaptureSchedule.nextWeekly(after: capture.startedAt, now: CaptureRunner.now())
        let next = Capture(projectID: capture.projectID, connectionID: capture.connectionID, mode: capture.mode, startedAt: start,
                           endsAt: start.addingTimeInterval(capture.endsAt.timeIntervalSince(capture.startedAt)),
                           message: "Scheduled: repeats weekly.", repeatsWeekly: true)
        saveCapture(next)
        CaptureRunner.shared(for: self).start(next)
    }

    private func currentFinding(_ finding: DatabaseFinding) -> DatabaseFinding {
        findings[finding.projectID]?.first { $0.id == finding.id && $0.connectionID == finding.connectionID } ?? finding
    }

    private static var profileCache: [UUID: ServerProfile] = [:]

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d HH:mm"
        return f
    }()
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
