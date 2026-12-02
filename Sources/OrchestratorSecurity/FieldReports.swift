import Foundation
import OrchestratorCore
import OrchestratorShared

// Field reports (spec §7): Grok searches X and the web for what developers
// say about one CVE. This file holds the prompt, the parser, the policy
// (when a report runs by itself, when it is refreshed, the daily budget)
// and the runner that calls `AskGrok` in-process with a concurrency cap.
// The answer is untrusted web content: the parser only extracts data, and
// nothing here closes or edits a finding.

/// What one Grok run returned, engine-neutral so tests can hand the
/// runner a canned answer. `AskGrokAnswer` and the `ask_grok` command
/// result both convert to it.
public struct FieldReportAnswer: Equatable, Sendable {
    public var text: String
    public var sessionID: String?
    public var costUSD: Double?
    public var durationMS: Int?
    public var runFolder: String?

    public init(text: String, sessionID: String? = nil, costUSD: Double? = nil, durationMS: Int? = nil, runFolder: String? = nil) {
        self.text = text
        self.sessionID = sessionID
        self.costUSD = costUSD
        self.durationMS = durationMS
        self.runFolder = runFolder
    }

    public init(_ answer: AskGrokAnswer, runFolder: String? = nil) {
        self.init(text: answer.text, sessionID: answer.sessionID, costUSD: answer.costUSD,
                  durationMS: answer.durationMS, runFolder: runFolder)
    }

    /// From `AskGrok.execute`'s result dictionary (`answer`, `grok_session_id`,
    /// `cost_usd`, `duration_seconds`, `run_dir`).
    public init?(commandResult: AnyCodable) {
        guard let text = commandResult.str("answer") else { return nil }
        let d = commandResult.dict ?? [:]
        self.init(text: text,
                  sessionID: d["grok_session_id"] as? String,
                  costUSD: (d["cost_usd"] as? NSNumber)?.doubleValue,
                  durationMS: (d["duration_seconds"] as? NSNumber).map { Int($0.doubleValue * 1000) },
                  runFolder: d["run_dir"] as? String)
    }

    /// `x.com/<user>/status/<id>` links in the answer, deduplicated.
    public var xPostLinks: [String] {
        let pattern = #"https?://(?:www\.)?(?:x|twitter)\.com/[A-Za-z0-9_]+/status/[0-9]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var seen = Set<String>()
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard let r = Range(m.range, in: text) else { return nil }
            let link = String(text[r])
            return seen.insert(link).inserted ? link : nil
        }
    }
}

public enum FieldReports {
    public static let effort = "low"
    /// What one `low` run costs on average (measured $0.12–$0.23), used to
    /// decide whether today's budget still has room for one more.
    public static let estimatedCostUSD = 0.25
    public static let defaultDailyBudgetUSD = 5.0
    /// Refreshed daily for this long while a finding stays open.
    public static let refreshWindowDays = 7
    public static let maxConcurrentRuns = 2

    // MARK: Prompt

    /// The spec §7 template, filled from the record. `affected` are the
    /// record's package / product entries with their ranges; `fixed` is the
    /// best fixed version the matcher found (nil → "none stated").
    public static func prompt(cve: CVESummary, affected: [AffectedPackage], fixed: String?) -> String {
        let title = cve.title.isEmpty ? String(cve.summary.prefix(120)) : cve.title
        let affectedText = affected.isEmpty ? "not stated" : affected.map(describe).joined(separator: "; ")
        let fixedText = fixed ?? (affected.flatMap(\.fixedVersions).first.map { _ in affected.flatMap(\.fixedVersions).joined(separator: ", ") } ?? "none stated")
        return """
        Search X (x.com) first, then the web, for what developers are saying about \(cve.id) (\(title); affected: \(affectedText); fixed per record: \(fixedText)). Answer tersely: 1) one-line summary; 2) the fix: fixed versions, patch commit or advisory, and whether it is confirmed by the maintainer or only claimed by others; 3) workarounds / mitigations if no fix exists; 4) exploitation: public PoC? in-the-wild reports?; 5) disagreement or caveats ("patch incomplete", "range wrong"). Cite every claim, X posts as x.com/<user>/status/<id>. Say plainly when X has nothing useful. End with one fenced `json` block:
        ```json
        {"summary": "...", "fix": {"versions": ["..."], "links": ["..."], "confirmedBy": "maintainer|thirdParty|none"}, "mitigations": ["..."], "exploitation": {"poc": true, "inTheWild": "reported|none|unknown"}, "disputes": [{"claim": "...", "source": "..."}], "xPosts": ["..."]}
        ```
        """
    }

    /// `undici (npm) 6.0.0 ≤ v < 6.21.1`, `PHP Group PHP 8.2.* < 8.2.35`.
    static func describe(_ a: AffectedPackage) -> String {
        var name = a.package ?? a.product ?? "?"
        if let vendor = a.vendor, a.package == nil, vendor.lowercased() != "n/a" { name = "\(vendor) \(name)" }
        if let eco = a.ecosystem { name += " (\(eco.rawValue))" }
        var parts: [String] = []
        for range in a.ranges where range.isEvaluable {
            var intro: String?
            for event in range.events {
                switch event {
                case .introduced(let v): intro = v == "0" ? nil : v
                case .fixed(let v):
                    parts.append(intro.map { "\($0) ≤ v < \(v)" } ?? "< \(v)")
                    intro = nil
                case .lastAffected(let v):
                    parts.append(intro.map { "\($0) ≤ v ≤ \(v)" } ?? "≤ \(v)")
                    intro = nil
                case .limit(let v):
                    parts.append(intro.map { "\($0) ≤ v < \(v)" } ?? "< \(v)")
                    intro = nil
                }
            }
            if let intro { parts.append("≥ \(intro)") }
        }
        if !a.versions.isEmpty { parts.append(a.versions.prefix(8).joined(separator: ", ") + (a.versions.count > 8 ? ", …" : "")) }
        return parts.isEmpty ? name : "\(name) \(parts.joined(separator: ", "))"
    }

    // MARK: Parsing

    /// The LAST fenced ```json block of the answer, decoded leniently:
    /// missing keys take their defaults, wrong types are ignored. nil when
    /// there is no block or it isn't a JSON object.
    public static func parseStructured(_ text: String) -> FieldReport.Structured? {
        guard let block = lastJSONBlock(text),
              let object = try? JSONSerialization.jsonObject(with: Data(block.utf8)) as? [String: Any] else { return nil }
        var s = FieldReport.Structured()
        s.summary = object["summary"] as? String ?? ""
        if let fix = object["fix"] as? [String: Any] {
            s.fix.versions = strings(fix["versions"])
            s.fix.links = strings(fix["links"]).filter { $0.hasPrefix("http://") || $0.hasPrefix("https://") }
            switch (fix["confirmedBy"] as? String ?? fix["confirmed_by"] as? String ?? "").lowercased() {
            case "maintainer": s.fix.confirmedBy = .maintainer
            case "thirdparty", "third_party", "third-party", "others": s.fix.confirmedBy = .thirdParty
            default: s.fix.confirmedBy = .none
            }
        }
        s.mitigations = strings(object["mitigations"])
        if let e = object["exploitation"] as? [String: Any] {
            s.exploitation.poc = bool(e["poc"])
            switch (e["inTheWild"] as? String ?? e["in_the_wild"] as? String ?? "").lowercased() {
            case "reported", "yes", "true": s.exploitation.inTheWild = .reported
            case "none", "no", "false": s.exploitation.inTheWild = .none
            default: s.exploitation.inTheWild = .unknown
            }
        }
        if let list = object["disputes"] as? [Any] {
            s.disputes = list.compactMap { entry in
                if let d = entry as? [String: Any], let claim = d["claim"] as? String {
                    return FieldReport.Dispute(claim: claim, source: d["source"] as? String)
                }
                if let claim = entry as? String { return FieldReport.Dispute(claim: claim) }
                return nil
            }
        }
        s.xPosts = strings(object["xPosts"] ?? object["x_posts"])
        return s
    }

    static func lastJSONBlock(_ text: String) -> String? {
        let pattern = "```[ \\t]*(?:json|JSON)?[ \\t]*\\r?\\n([\\s\\S]*?)\\r?\\n[ \\t]*```"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for m in matches.reversed() {
            guard let r = Range(m.range(at: 1), in: text) else { continue }
            let body = text[r].trimmingCharacters(in: .whitespacesAndNewlines)
            if body.hasPrefix("{") { return body }
        }
        return nil
    }

    private static func strings(_ any: Any?) -> [String] {
        if let list = any as? [Any] { return list.compactMap { $0 as? String ?? ($0 as? NSNumber)?.stringValue } }
        if let one = any as? String { return [one] }
        return []
    }

    private static func bool(_ any: Any?) -> Bool {
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber { return n.boolValue }
        if let s = any as? String { return ["true", "yes", "1"].contains(s.lowercased()) }
        return false
    }

    // MARK: Building

    public static func report(cveID: String, answer: FieldReportAnswer, effort: String = FieldReports.effort,
                              recordUpdatedAt: Date?, now: Date = Date()) -> FieldReport {
        FieldReport(cveID: cveID, createdAt: now, effort: effort, costUSD: answer.costUSD, durationMS: answer.durationMS,
                    xPostCount: answer.xPostLinks.count, structured: parseStructured(answer.text), text: answer.text,
                    grokSessionID: answer.sessionID, runFolder: answer.runFolder, recordUpdatedAt: recordUpdatedAt)
    }

    // MARK: Policy

    /// Spec §7: a report runs by itself for a CVE that has a finding in a
    /// project and is KEV, Critical, or has no fix. This Mac findings and
    /// `possible` (name-only) matches don't trigger one.
    public static func isAutoEligible(cve: CVESummary, findings: [Finding]) -> Bool {
        let projectFindings = findings.filter { $0.cveID == cve.id && $0.scope.projectID != nil && !$0.possible && $0.status != .ignored && $0.status != .fixed }
        guard !projectFindings.isEmpty else { return false }
        if cve.isKEV || cve.severity == .critical { return true }
        return projectFindings.contains(where: \.noFix)
    }

    /// Spec §7: refresh when the record's `updatedAt` moved past what the
    /// report was asked about, when KEV added the CVE since, else once a
    /// day for `refreshWindowDays` while a finding is open.
    public static func isRefreshDue(report: FieldReport, cve: CVESummary, hasOpenFinding: Bool, now: Date = Date()) -> Bool {
        if let updated = cve.updatedAt, updated > (report.recordUpdatedAt ?? .distantPast) + 1 { return true }
        if let kev = cve.kevAddedAt, kev > report.createdAt { return true }
        guard hasOpenFinding else { return false }
        let age = now.timeIntervalSince(report.createdAt)
        guard age >= 24 * 3600 else { return false }
        let firstSeen = cve.seenAt ?? report.createdAt
        return now.timeIntervalSince(firstSeen) <= Double(refreshWindowDays) * 24 * 3600
    }

    public struct Budget: Equatable, Sendable {
        public var dailyUSD: Double
        public var spentTodayUSD: Double
        public var estimateUSD: Double

        public init(dailyUSD: Double = FieldReports.defaultDailyBudgetUSD, spentTodayUSD: Double, estimateUSD: Double = FieldReports.estimatedCostUSD) {
            self.dailyUSD = dailyUSD
            self.spentTodayUSD = spentTodayUSD
            self.estimateUSD = estimateUSD
        }

        public var remainingUSD: Double { max(0, dailyUSD - spentTodayUSD) }
        /// One more run fits: spent so far plus the estimate stays within
        /// the budget. Over budget, automatic runs wait for tomorrow and
        /// on-demand ones ask first (the caller decides which).
        public var allowsRun: Bool { spentTodayUSD + estimateUSD <= dailyUSD }
    }

    /// The ledger: the cost of every report created today (local calendar day).
    public static func spentToday(reports: [FieldReport], now: Date = Date(), calendar: Calendar = .current) -> Double {
        reports.filter { calendar.isDate($0.createdAt, inSameDayAs: now) }.reduce(0) { $0 + ($1.costUSD ?? 0) }
    }
}

// MARK: - Runner

/// How a field report reaches Grok. The app uses `AskGrokFieldReportEngine`;
/// tests inject a canned one.
public protocol FieldReportEngine: Sendable {
    func ask(question: String, effort: String) async throws -> FieldReportAnswer
}

/// `AskGrok.execute` in-process, exactly as the `ask_grok` control command
/// runs it (`ControlServer`): empty workspace, web tools only,
/// `ORCHESTRATOR_*` scrubbed, question via `--prompt-file --verbatim`.
public struct AskGrokFieldReportEngine: FieldReportEngine {
    public init() {}
    public func ask(question: String, effort: String) async throws -> FieldReportAnswer {
        let result = try await AskGrok.execute(["question": AnyCodable(question), "effort": AnyCodable(effort)])
        guard let answer = FieldReportAnswer(commandResult: result) else {
            throw CommandError("ask_grok returned no answer")
        }
        return answer
    }
}

/// Runs field reports through an engine, at most `maxConcurrentRuns` at a
/// time; a CVE already in flight is joined, not asked twice.
public actor FieldReportRunner {
    public struct Request: Sendable {
        public var cve: CVESummary
        public var affected: [AffectedPackage]
        public var fixed: String?
        public init(cve: CVESummary, affected: [AffectedPackage] = [], fixed: String? = nil) {
            self.cve = cve
            self.affected = affected
            self.fixed = fixed
        }
    }

    let engine: FieldReportEngine
    let limit: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var inFlight: [String: Task<FieldReport, Error>] = [:]

    public init(engine: FieldReportEngine = AskGrokFieldReportEngine(), maxConcurrent: Int = FieldReports.maxConcurrentRuns) {
        self.engine = engine
        self.limit = max(1, maxConcurrent)
    }

    public var activeCount: Int { running }

    public func run(_ request: Request, effort: String = FieldReports.effort) async throws -> FieldReport {
        if let task = inFlight[request.cve.id] { return try await task.value }
        let task = Task<FieldReport, Error> { [engine] in
            await self.acquire()
            defer { self.release() }
            let question = FieldReports.prompt(cve: request.cve, affected: request.affected, fixed: request.fixed)
            let answer = try await engine.ask(question: question, effort: effort)
            return FieldReports.report(cveID: request.cve.id, answer: answer, effort: effort, recordUpdatedAt: request.cve.updatedAt)
        }
        inFlight[request.cve.id] = task
        defer { inFlight[request.cve.id] = nil }
        return try await task.value
    }

    private func acquire() async {
        if running < limit {
            running += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
        running += 1
    }

    private func release() {
        running -= 1
        if !waiters.isEmpty { waiters.removeFirst().resume() }
    }
}
