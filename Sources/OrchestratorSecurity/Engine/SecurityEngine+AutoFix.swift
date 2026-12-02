import Foundation
import OrchestratorCore
import OrchestratorShared

// Alerts (spec §10) and Fix / Mitigate with agent (spec §11), including the
// automatic queue for known-exploited (and, when switched on, Critical)
// findings. The engine decides when; the app's `SecurityFixLauncher`
// creates the worktree and spawns the terminal.

extension SecurityEngine {
    // MARK: Manual

    /// Fix with agent, by hand: caps don't apply. Returns the agent's
    /// session (the existing one when the finding is already `fixing`).
    public func startFix(findingID: String) async throws -> UUID {
        try await startAgent(findingID: findingID, mode: .fix)
    }

    public func startMitigate(findingID: String) async throws -> UUID {
        try await startAgent(findingID: findingID, mode: .mitigate)
    }

    private func startAgent(findingID: String, mode: SecurityFixMode) async throws -> UUID {
        guard let finding = db.finding(id: findingID) else { throw SecurityEngineError.unknownFinding(findingID) }
        if finding.status == .fixing, let session = finding.agentSessionID { return session }
        guard finding.scope.projectID != nil else { throw SecurityEngineError.notFixable("Fix with agent is not offered for This Mac") }
        guard let session = await launch(finding: finding, mode: mode) else { throw SecurityEngineError.launchFailed(findingID) }
        emit(.findingsChanged)
        return session
    }

    // MARK: Automatic queue

    /// Starts an agent for every eligible finding the caps allow; the rest
    /// stay queued (re-derived from the findings table on the next pump).
    /// Returns the sessions started, by finding id.
    @discardableResult
    func pumpAutoFix() async -> [String: UUID] {
        let s = settings
        // The Lab scans the same projects as the daily driver; its own queue
        // would open duplicate fix pull requests.
        guard !AppFlavor.isLab, launcher != nil, s.autoFixKEV || s.autoFixCritical else { return [:] }
        let projects = Dictionary((await projectsProvider.projects()).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let live = liveFindings()

        // Running: one agent per (project, vuln) counts once. A finding whose
        // pull request is open is done from the queue's point of view: it
        // holds no slot and is never started again.
        var runningKeys = Set(live.filter { $0.status == .fixing && $0.prURL == nil }.map(Self.autoFixKey))
        let awaitingMerge = Set(live.filter { $0.status == .fixing && $0.prURL != nil }.map(Self.autoFixKey))
        for id in launching { if let f = db.finding(id: id) { runningKeys.insert(Self.autoFixKey(f)) } }
        var perProject: [UUID: Int] = [:]
        for key in runningKeys {
            if let pid = UUID(uuidString: String(key.split(separator: "|")[0])) { perProject[pid, default: 0] += 1 }
        }
        var total = runningKeys.count

        // Candidates: open, in a starred project, not name-only, KEV (or
        // Critical when enabled); one per (project, vuln), the main
        // checkout's when it has it.
        let candidates = live.filter { f in
            f.status == .open && !f.possible && f.scope.projectID.flatMap { projects[$0]?.autoScan } == true
        }
        let summaries = Dictionary(db.summaries(ids: Array(Set(candidates.compactMap(\.cveID)))).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var grouped: [String: [Finding]] = [:]
        for f in candidates {
            guard let cve = f.cveID.flatMap({ summaries[$0] }) else { continue }
            let eligible = (s.autoFixKEV && cve.isKEV) || (s.autoFixCritical && cve.severity == .critical)
            guard eligible else { continue }
            let key = Self.autoFixKey(f)
            guard !runningKeys.contains(key), !awaitingMerge.contains(key), !autoFixAttempted.contains(key) else { continue }
            grouped[key, default: []].append(f)
        }
        var picks: [(Finding, CVESummary)] = []
        for (_, group) in grouped {
            guard let pid = group.first?.scope.projectID else { continue }
            let main = projects[pid]?.mainCheckout
            let pick = group.first { $0.scope.checkoutPath == main } ?? group.sorted { $0.firstSeenAt < $1.firstSeenAt }[0]
            if let cve = pick.cveID.flatMap({ summaries[$0] }) { picks.append((pick, cve)) }
        }
        // KEV first, then oldest first.
        picks.sort { a, b in
            if a.1.isKEV != b.1.isKEV { return a.1.isKEV }
            return a.0.firstSeenAt < b.0.firstSeenAt
        }

        var started: [String: UUID] = [:]
        for (finding, _) in picks {
            guard let pid = finding.scope.projectID else { continue }
            guard total < s.maxAutoFixTotal, perProject[pid, default: 0] < s.maxAutoFixPerProject else { continue }
            let key = Self.autoFixKey(finding)
            autoFixAttempted.insert(key)
            total += 1
            perProject[pid, default: 0] += 1
            if let session = await launch(finding: finding, mode: finding.noFix ? .mitigate : .fix) {
                started[finding.id] = session
            }
        }
        return started
    }

    static func autoFixKey(_ f: Finding) -> String {
        "\(f.scope.projectID?.uuidString ?? "mac")|\(f.vulnID)"
    }

    /// The main branch fetched fresh, the brief (`FixBrief`, a pull
    /// request into that branch), the launcher (a worktree forked from the
    /// fetched branch), then `fixing` with the session. nil when the
    /// launcher is missing or failed.
    func launch(finding: Finding, mode: SecurityFixMode) async -> UUID? {
        guard let launcher, let projectID = finding.scope.projectID else { return nil }
        launching.insert(finding.id)
        defer { launching.remove(finding.id) }
        guard let project = await projectsProvider.projects().first(where: { $0.id == projectID }) else { return nil }
        let head = await refreshMainHead(project: project, fetch: true)
        let brief = FixBrief.brief(mode: mode, finding: finding, base: head)
        let cve = finding.cveID.flatMap { db.summary(id: $0) }
        do {
            let session = try await launcher.launch(finding: finding, cve: cve, brief: brief.text(cve: cve, fieldReport: finding.cveID.flatMap { db.fieldReport(cveID: $0) }),
                                                    mode: mode, base: head)
            try db.setFindingAgent(id: finding.id, sessionID: session)
            return session
        } catch {
            Log.info("security: agent launch for \(finding.vulnID) / \(finding.package) failed: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: Alerts

    /// Evaluates the rules for each finding and delivers what is louder
    /// than anything sent before for its `(project, vuln)`.
    func deliverAlerts(for findings: [Finding], started: [String: UUID]) async {
        let s = settings
        let projects = Dictionary((await projectsProvider.projects()).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var delivered = Set<String>()
        // Old CVEs a scan turned up, per project: one digest each.
        var digests: [UUID?: [(Finding, CVESummary?, SecurityAlertLevel)]] = [:]
        for f in findings {
            // A project that isn't starred is scanned by hand and never alerts.
            if let pid = f.scope.projectID, projects[pid]?.autoScan != true { continue }
            let cve = f.cveID.flatMap { db.summary(id: $0) }
            let level = SecurityAlerts.level(finding: f, cve: cve, settings: s)
            let sent = Set(SecurityAlertLevel.allCases.filter { db.alertWasSent(projectID: f.scope.projectID, vulnID: f.vulnID, level: $0.rawValue) })
            guard let deliver = SecurityAlerts.decide(level: level, alreadySent: sent) else { continue }
            let key = "\(f.scope.projectID?.uuidString ?? "mac")|\(f.vulnID)|\(deliver.rawValue)"
            guard delivered.insert(key).inserted else { continue }
            if SecurityAlerts.isOldNews(finding: f, cve: cve) {
                digests[f.scope.projectID, default: []].append((f, cve, deliver))
                continue
            }
            let session = started[f.id] ?? (f.status == .fixing ? f.agentSessionID : nil)
            let alert = SecurityAlert(level: deliver, project: f.scope.projectID.flatMap { projects[$0] }, finding: f, cve: cve, autoFixSession: session)
            await alertSink.deliver(alert)
            try? db.recordAlertSent(projectID: f.scope.projectID, vulnID: f.vulnID, level: deliver.rawValue, at: now())
        }
        for (projectID, entries) in digests {
            // The worst one leads; the digest is a notification at most (old,
            // non-KEV news never rings the phone).
            let ordered = entries.sorted {
                s.effectiveSeverity($0.1?.severity) > s.effectiveSeverity($1.1?.severity)
            }
            guard let lead = ordered.first else { continue }
            let alert = SecurityAlert(level: min(lead.2, .notification), project: projectID.flatMap { projects[$0] },
                                      finding: lead.0, cve: lead.1, alsoCount: ordered.count - 1)
            await alertSink.deliver(alert)
            for (f, _, level) in ordered {
                try? db.recordAlertSent(projectID: f.scope.projectID, vulnID: f.vulnID, level: level.rawValue, at: now())
            }
        }
    }
}

public enum SecurityEngineError: Error, LocalizedError, Equatable {
    case unknownFinding(String)
    case notFixable(String)
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unknownFinding(let id): return "no finding \(id)"
        case .notFixable(let why): return why
        case .launchFailed(let id): return "the agent for \(id) could not be started"
        }
    }
}
