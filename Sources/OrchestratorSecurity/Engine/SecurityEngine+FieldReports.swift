import Foundation
import OrchestratorCore

// Field reports (spec §7): automatic runs per `FieldReports.isAutoEligible`
// / `isRefreshDue` within the daily budget, on-demand runs, both through
// `FieldReportRunner` (2 at a time, one per CVE). Reports go to the
// database; the engine only reports how many are in flight.

/// What `requestFieldReport` did.
public enum FieldReportOutcome: Sendable, Equatable {
    case ran(FieldReport)
    /// Not forced and today's ledger plus one run would exceed the budget:
    /// the UI asks first, then calls again with `force: true`.
    case overBudget(FieldReports.Budget)
    case failed(String)
}

extension SecurityEngine {
    public var fieldReportsInFlightCount: Int { fieldReportsInFlight.count }

    /// Today's ledger against the Settings budget.
    public func fieldReportBudget() -> FieldReports.Budget {
        let start = Calendar.current.startOfDay(for: now())
        return FieldReports.Budget(dailyUSD: settings.fieldReportDailyBudgetUSD, spentTodayUSD: db.fieldReportCost(since: start))
    }

    /// On demand ("Field report", "Ask again", `cve_field_report`).
    /// Without `force` the budget is honoured; a run already in flight for
    /// the CVE is joined.
    public func requestFieldReport(cveID: String, force: Bool) async -> FieldReportOutcome {
        guard let cve = db.summary(id: cveID) else { return .failed("\(cveID) is not in the store") }
        if !force, !fieldReportsInFlight.contains(cveID) {
            let budget = fieldReportBudget()
            guard budget.allowsRun else { return .overBudget(budget) }
        }
        if let report = await runFieldReport(cve: cve) { return .ran(report) }
        return .failed("the field report for \(cveID) did not complete")
    }

    /// Spec §7 "when it runs": for each CVE, a first report when it is
    /// auto-eligible, a refresh when due; skipped (for tomorrow) when
    /// today's budget has no room. Runs are detached so the pipeline never
    /// waits on Grok.
    func autoFieldReports(cveIDs: [String]) {
        let s = settings
        guard s.fieldReportsAuto || s.fieldReportsRefresh, !cveIDs.isEmpty else { return }
        let live = liveFindings()
        for id in cveIDs where !fieldReportsInFlight.contains(id) {
            guard let cve = db.summary(id: id) else { continue }
            let mine = live.filter { $0.cveID == id }
            if let report = db.fieldReport(cveID: id) {
                guard s.fieldReportsRefresh, FieldReports.isRefreshDue(report: report, cve: cve, hasOpenFinding: !mine.isEmpty, now: now()) else { continue }
            } else {
                guard s.fieldReportsAuto, FieldReports.isAutoEligible(cve: cve, findings: mine) else { continue }
            }
            guard fieldReportBudget().allowsRun else {
                Log.info("security: field report for \(id) waits for tomorrow's budget")
                continue
            }
            fieldReportsInFlight.insert(id)
            emit(.fieldReportsInFlight(fieldReportsInFlight.count))
            Task { [weak self] in
                guard let self else { return }
                _ = await self.runFieldReport(cve: cve)
            }
        }
    }

    /// One run through the runner, stored on success. Returns nil when
    /// Grok failed (the error is logged; nothing else breaks).
    func runFieldReport(cve: CVESummary) async -> FieldReport? {
        fieldReportsInFlight.insert(cve.id)
        emit(.fieldReportsInFlight(fieldReportsInFlight.count))
        defer {
            fieldReportsInFlight.remove(cve.id)
            emit(.fieldReportsInFlight(fieldReportsInFlight.count))
        }
        let affected = db.affected(cveIDs: [cve.id]).map(\.package)
        let fixed = liveFindings().first { $0.cveID == cve.id && $0.fixed != nil }?.fixed
        do {
            var report = try await reportRunner.run(FieldReportRunner.Request(cve: cve, affected: affected, fixed: fixed))
            report.createdAt = now()
            try db.putFieldReport(report)
            emit(.findingsChanged)
            return report
        } catch {
            Log.info("security: field report for \(cve.id) failed: \(error.localizedDescription)")
            return nil
        }
    }
}
