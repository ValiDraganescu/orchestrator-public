import Foundation

// The doctor: every external thing the app leans on (CLIs, models, keychain
// secrets, services, permissions) owns one `DoctorCheck`; the registry runs
// them all and renders one `DoctorReport` — the same one the `doctor` MCP
// tool returns and Settings → Doctor shows.
//
// Features register their checks at app boot (`DoctorRegistry.shared
// .register`), the way they install control handlers.
//
// SCAFFOLD: the doctor worker fills in the check catalogue, the runner and
// the Settings pane. Keep the report shape — the design and the MCP tool
// description already name these fields.

public enum DoctorStatus: String, Codable, Sendable {
    case ok
    /// Works, but something is degraded or will break soon.
    case attention
    case missing
    /// Not configured on purpose (optional integration, feature off).
    case off
}

public struct DoctorCheckResult: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var group: String
    public var name: String
    public var status: DoctorStatus
    public var detail: String
    /// What stops working when the status is not ok.
    public var impact: String?
    /// How to fix it, as a command or a sentence.
    public var fix: String?
    /// Feature ids that need this check to be ok (e.g. `pull-requests`).
    public var neededBy: [String]
    public var durationMs: Int

    public init(id: String, group: String, name: String, status: DoctorStatus, detail: String, impact: String? = nil, fix: String? = nil, neededBy: [String] = [], durationMs: Int = 0) {
        self.id = id
        self.group = group
        self.name = name
        self.status = status
        self.detail = detail
        self.impact = impact
        self.fix = fix
        self.neededBy = neededBy
        self.durationMs = durationMs
    }
}

public struct DoctorReport: Codable, Sendable {
    public var ok: Bool
    public var summary: Summary
    /// One line an agent relays verbatim.
    public var message: String
    public var checks: [DoctorCheckResult]
    public var ranAt: Date
    public var durationMs: Int

    public struct Summary: Codable, Sendable {
        public var ok: Int
        public var attention: Int
        public var missing: Int
        public var off: Int
        public init(ok: Int, attention: Int, missing: Int, off: Int) {
            self.ok = ok
            self.attention = attention
            self.missing = missing
            self.off = off
        }
    }

    public init(ok: Bool, summary: Summary, message: String, checks: [DoctorCheckResult], ranAt: Date, durationMs: Int) {
        self.ok = ok
        self.summary = summary
        self.message = message
        self.checks = checks
        self.ranAt = ranAt
        self.durationMs = durationMs
    }
}

/// One dependency's check. `run` must be cheap enough to run in a batch
/// (filesystem probes, `--version`, a keychain read, a short request) and
/// must never block the main actor.
public struct DoctorCheck: Sendable {
    public var id: String
    public var group: String
    public var name: String
    public var neededBy: [String]
    public var run: @Sendable () async -> DoctorCheckResult

    public init(id: String, group: String, name: String, neededBy: [String] = [], run: @escaping @Sendable () async -> DoctorCheckResult) {
        self.id = id
        self.group = group
        self.name = name
        self.neededBy = neededBy
        self.run = run
    }
}

public actor DoctorRegistry {
    public static let shared = DoctorRegistry()

    private var checks: [DoctorCheck] = []
    private var lastReport: DoctorReport?

    public init() {}

    public func register(_ check: DoctorCheck) {
        checks.removeAll { $0.id == check.id }
        checks.append(check)
    }

    public func register(_ batch: [DoctorCheck]) {
        for c in batch { register(c) }
    }

    public var registered: [DoctorCheck] { checks }

    /// The last report, if any run has completed.
    public var cached: DoctorReport? { lastReport }

    /// Run every check (concurrently) and build the report. `only` limits
    /// the run to checks needed by that feature id.
    public func run(only feature: String? = nil) async -> DoctorReport {
        let started = Date()
        let selected = checks.filter { feature == nil || $0.neededBy.contains(feature!) }
        var results: [DoctorCheckResult] = []
        await withTaskGroup(of: DoctorCheckResult.self) { group in
            for check in selected {
                group.addTask {
                    let t0 = Date()
                    var r = await check.run()
                    r.durationMs = Int(Date().timeIntervalSince(t0) * 1000)
                    return r
                }
            }
            for await r in group { results.append(r) }
        }
        let order = Dictionary(selected.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        results.sort { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
        let report = DoctorReport.build(results: results, ranAt: started)
        lastReport = report
        return report
    }

    /// Only the checks with these ids, in the order given (the welcome
    /// tour's tools slide). Not cached: `cached` stays the last full report.
    public func run(ids: [String]) async -> [DoctorCheckResult] {
        let selected = ids.compactMap { id in checks.first { $0.id == id } }
        var results: [DoctorCheckResult] = []
        await withTaskGroup(of: DoctorCheckResult.self) { group in
            for check in selected { group.addTask { await check.run() } }
            for await r in group { results.append(r) }
        }
        return ids.compactMap { id in results.first { $0.id == id } }
    }
}

extension DoctorReport {
    public static func build(results: [DoctorCheckResult], ranAt: Date) -> DoctorReport {
        let summary = Summary(
            ok: results.filter { $0.status == .ok }.count,
            attention: results.filter { $0.status == .attention }.count,
            missing: results.filter { $0.status == .missing }.count,
            off: results.filter { $0.status == .off }.count
        )
        return DoctorReport(
            ok: summary.missing == 0,
            summary: summary,
            message: message(for: results, summary: summary),
            checks: results,
            ranAt: ranAt,
            durationMs: Int(Date().timeIntervalSince(ranAt) * 1000)
        )
    }

    /// The one line an agent relays: nothing wrong → a reassurance with the
    /// counts; otherwise what is missing (with its impact) and what needs
    /// attention, by name, so the user knows where to look without the table.
    static func message(for results: [DoctorCheckResult], summary: Summary) -> String {
        let missing = results.filter { $0.status == .missing }
        let attention = results.filter { $0.status == .attention }
        if results.isEmpty {
            return "No checks ran."
        }
        if missing.isEmpty && attention.isEmpty {
            let off = summary.off == 0 ? "" : ", \(summary.off) optional integration\(summary.off == 1 ? "" : "s") off"
            return "Everything the app needs is installed and working (\(summary.ok) checks ok\(off))."
        }
        var parts: [String] = []
        if !missing.isEmpty {
            let items = missing.map { r in r.impact.map { "\(r.name) (\($0))" } ?? r.name }
            parts.append("\(missing.count) missing: " + items.joined(separator: "; ") + ".")
        }
        if !attention.isEmpty {
            let verb = attention.count == 1 ? "needs" : "need"
            parts.append("\(attention.count) \(verb) attention: " + attention.map(\.name).joined(separator: ", ") + ".")
        }
        return parts.joined(separator: " ")
    }
}
