import Foundation
import OrchestratorCore

// Doctor checks of CVE Watch (spec §13), registered by the app at boot
// next to the Core catalogue (`DoctorRegistry.shared.register(
// SecurityDoctorChecks.all(...))`). Each check is a cheap read of
// `security.sqlite` (feed state, today's field-report spend) or a
// filesystem probe (the grok binary); nothing here touches the network.
//
// Ids: `security.cve-feed`, `security.kev-feed`, `security.osv`,
// `security.lockfiles`, `security.grok`, `security.field-report-budget`.
// All are needed by the `cve-watch` feature.

/// A lockfile the scanner could not read. The inventory does not record
/// these yet, so the app hands the check a provider (the SecurityStore's
/// last scan errors); the default reports none.
public struct LockfileProblem: Hashable, Sendable {
    public var project: String
    public var file: String
    public var message: String
    public init(project: String, file: String, message: String) {
        self.project = project
        self.file = file
        self.message = message
    }
}

public enum SecurityDoctorChecks {
    public static let feature = "cve-watch"
    /// Spec §13: the CVE List feed is stale past this much after its due time.
    public static let cveFeedGrace: TimeInterval = 30 * 60
    /// Spec §13: KEV is stale when its last good fetch is older than this.
    public static let kevMaxAge: TimeInterval = 26 * 3600

    public static func all(database: @escaping @Sendable () -> SecurityDatabase?,
                           lockfileProblems: @escaping @Sendable () async -> [LockfileProblem] = { [] },
                           dailyBudgetUSD: @escaping @Sendable () -> Double = { FieldReports.defaultDailyBudgetUSD },
                           grokBinary: @escaping @Sendable () -> String? = { GrokBinary.resolve() },
                           now: @escaping @Sendable () -> Date = { Date() }) -> [DoctorCheck] {
        [
            cveFeed(database: database, now: now),
            kevFeed(database: database, now: now),
            osv(database: database, now: now),
            lockfiles(problems: lockfileProblems),
            grok(binary: grokBinary),
            budget(database: database, dailyBudgetUSD: dailyBudgetUSD, now: now),
        ]
    }

    // MARK: Feeds

    static func cveFeed(database: @escaping @Sendable () -> SecurityDatabase?, now: @escaping @Sendable () -> Date) -> DoctorCheck {
        DoctorCheck(id: "security.cve-feed", group: .security, name: "CVE List feed", neededBy: [feature]) { c in
            guard let db = database() else { return c.attention("security.sqlite could not be opened", impact: "no CVE records are collected", fix: "Settings → Security") }
            guard let state = db.feedState(.cveList) else {
                return c.attention("never synced", impact: "no new CVE records yet; findings come from OSV only", fix: "Settings → Security")
            }
            let t = now()
            let age = state.lastOKAt.map { Self.age(t.timeIntervalSince($0)) } ?? "never ok"
            if let due = state.nextDueAt, t.timeIntervalSince(due) > cveFeedGrace {
                let late = Self.span(t.timeIntervalSince(due))
                let error = state.lastError.map { " · last error: \($0)" } ?? ""
                return c.attention("stale: \(late) past due (last ok \(age))\(error)",
                                   impact: "new CVEs reach the app late", fix: "Settings → Security")
            }
            if let error = state.lastError {
                return c.attention("last ok \(age) · last error: \(error)", impact: "new CVEs may reach the app late", fix: "Settings → Security")
            }
            return c.ok("last ok \(age) · \(db.recordCount()) records")
        }
    }

    static func kevFeed(database: @escaping @Sendable () -> SecurityDatabase?, now: @escaping @Sendable () -> Date) -> DoctorCheck {
        DoctorCheck(id: "security.kev-feed", group: .security, name: "CISA KEV", neededBy: [feature]) { c in
            guard let db = database() else { return c.attention("security.sqlite could not be opened", impact: "known-exploited flags are not updated", fix: "Settings → Security") }
            guard let state = db.feedState(.kev), let lastOK = state.lastOKAt else {
                let error = db.feedState(.kev)?.lastError.map { " · last error: \($0)" } ?? ""
                return c.attention("never synced\(error)", impact: "known-exploited (KEV) flags and their alarms are missing", fix: "Settings → Security")
            }
            let since = now().timeIntervalSince(lastOK)
            if since > kevMaxAge {
                let error = state.lastError.map { " · last error: \($0)" } ?? ""
                return c.attention("stale: last ok \(Self.age(since))\(error)",
                                   impact: "a CVE added to KEV since then is not flagged or auto-fixed", fix: "Settings → Security")
            }
            return c.ok("last ok \(Self.age(since)) · \(db.kevCVEIDs().count) known exploited")
        }
    }

    static func osv(database: @escaping @Sendable () -> SecurityDatabase?, now: @escaping @Sendable () -> Date) -> DoctorCheck {
        DoctorCheck(id: "security.osv", group: .security, name: "OSV.dev", neededBy: [feature]) { c in
            guard let db = database() else { return c.attention("security.sqlite could not be opened", impact: "package matching is off", fix: "Settings → Security") }
            guard let state = db.feedState(.osv) else { return c.ok("not asked yet") }
            let t = now()
            if let error = state.lastError, state.lastOKAt.map({ $0 < (state.nextDueAt ?? t) }) ?? true {
                let last = state.lastOKAt.map { " · last ok \(Self.age(t.timeIntervalSince($0)))" } ?? ""
                return c.attention("unreachable: \(error)\(last)",
                                   impact: "lockfile dependencies are not matched against advisories; cve_check_package answers from the local store only",
                                   fix: "https://status.osv.dev")
            }
            let last = state.lastOKAt.map { "last ok \(Self.age(t.timeIntervalSince($0)))" } ?? "no run recorded"
            return c.ok(last)
        }
    }

    // MARK: Inventory

    static func lockfiles(problems: @escaping @Sendable () async -> [LockfileProblem]) -> DoctorCheck {
        DoctorCheck(id: "security.lockfiles", group: .security, name: "Lockfile parsing", neededBy: [feature]) { c in
            let list = await problems()
            guard !list.isEmpty else { return c.ok("every lockfile parsed") }
            let shown = list.prefix(5).map { "\($0.project): \($0.file) (\($0.message))" }
            let more = list.count > 5 ? " · \(list.count - 5) more" : ""
            let projects = Set(list.map(\.project)).sorted().joined(separator: ", ")
            return c.attention("\(list.count) lockfile\(list.count == 1 ? "" : "s") could not be read: " + shown.joined(separator: "; ") + more,
                               impact: "dependencies in \(projects) are not matched against advisories",
                               fix: "Settings → Security")
        }
    }

    // MARK: Field reports

    static func grok(binary: @escaping @Sendable () -> String?) -> DoctorCheck {
        DoctorCheck(id: "security.grok", group: .security, name: "Grok (field reports)", neededBy: [feature]) { c in
            guard let bin = binary() else {
                return c.off("grok not installed · field reports off: no X / web research on a CVE's fix and exploitation",
                             fix: "https://docs.x.ai/docs/grok-build")
            }
            return c.ok("field reports on · \(abbreviate(bin))")
        }
    }

    static func budget(database: @escaping @Sendable () -> SecurityDatabase?, dailyBudgetUSD: @escaping @Sendable () -> Double,
                       now: @escaping @Sendable () -> Date) -> DoctorCheck {
        DoctorCheck(id: "security.field-report-budget", group: .security, name: "Field report budget", neededBy: [feature]) { c in
            guard let db = database() else { return c.attention("security.sqlite could not be opened", impact: "today's spend is unknown", fix: "Settings → Security") }
            let t = now()
            let spent = db.fieldReportCost(since: Calendar.current.startOfDay(for: t))
            let budget = FieldReports.Budget(dailyUSD: dailyBudgetUSD(), spentTodayUSD: spent)
            let line = String(format: "$%.2f of $%.2f spent today", spent, budget.dailyUSD)
            if !budget.allowsRun {
                return c.attention("daily budget hit: \(line)",
                                   impact: "automatic field reports wait for tomorrow; on-demand ones ask first",
                                   fix: "Settings → Security")
            }
            return c.ok(line)
        }
    }

    // MARK: Helpers

    static func age(_ seconds: TimeInterval) -> String { span(seconds) + " ago" }

    static func span(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 90 { return "\(s) s" }
        if s < 90 * 60 { return "\(s / 60) min" }
        if s < 36 * 3600 { return "\(s / 3600) h" }
        return "\(s / 86_400) d"
    }

    static func abbreviate(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}
