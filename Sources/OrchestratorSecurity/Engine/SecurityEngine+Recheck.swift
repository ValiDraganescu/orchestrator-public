import Foundation
import OrchestratorCore

// A matcher fix doesn't touch the findings it already wrote: a finding
// only closes when its version leaves the inventory, and a version whose
// rows didn't change is never matched again. So when `Matcher.revision`
// moves past what the store was last re-checked against, every open CNA
// finding (fast path: vuln id = CVE id; OSV's own findings are OSV's
// verdict) is run through the current matcher once, against its stored
// record and affected rows:
// - no longer matched → ignored, with a reason saying why (never deleted,
//   never `fixed`: the version is still installed, it just isn't affected);
// - still matched → its fix, fix source and `possible` follow the new rules.
// Findings an agent is working on (`fixing`) keep their status; only their
// fix data is refreshed.

extension SecurityEngine {
    /// What one re-check did.
    public struct RecheckResult: Equatable, Sendable {
        public var checked = 0
        public var notAffected: [String] = []
        public var updated: [String] = []
    }

    /// Runs once per `Matcher.revision` (the store remembers the last one).
    @discardableResult
    public func recheckStoredFindings(force: Bool = false) -> RecheckResult {
        var result = RecheckResult()
        guard force || db.recheckedMatcherRevision() < Matcher.revision else { return result }
        let candidates = (db.findings(status: .open) + db.findings(status: .fixing))
            .filter { $0.cveID != nil && $0.vulnID == $0.cveID && !$0.ecosystem.isDistro }
        let byCVE = Dictionary(grouping: candidates, by: { $0.cveID ?? "" })
        let summaries = Dictionary(db.summaries(ids: Array(byCVE.keys)).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let affected = Dictionary(grouping: db.affected(cveIDs: Array(byCVE.keys)), by: \.cveID)
        let stamp = CVEDate.format(now()).prefix(10)
        for (cveID, findings) in byCVE {
            guard let cve = summaries[cveID] else { continue }
            let rows = (affected[cveID] ?? []).map(\.package)
            let report = db.fieldReport(cveID: cveID)
            for f in findings {
                result.checked += 1
                let item = InventoryItem(scope: f.scope, source: f.source, ecosystem: f.ecosystem, name: f.package, version: f.installed,
                                         direct: f.direct, depPath: f.depPath)
                let fresh = Matcher.fastPathFindings(cve: cve, affected: rows, inventory: [item], fieldReport: report, now: f.lastSeenAt).first
                guard let fresh else {
                    if f.status == .open {
                        try? db.ignoreFinding(id: f.id, reason: Self.notAffectedReason(f, rows: rows, on: String(stamp)), reviewAt: nil)
                        result.notAffected.append(f.id)
                    }
                    continue
                }
                guard fresh.fixed != f.fixed || fresh.fixSource != f.fixSource || fresh.possible != f.possible else { continue }
                var updated = f
                updated.fixed = fresh.fixed
                updated.fixSource = fresh.fixSource
                updated.possible = fresh.possible
                try? db.upsertFinding(updated)
                result.updated.append(f.id)
            }
        }
        try? db.setRecheckedMatcherRevision(Matcher.revision)
        if !result.notAffected.isEmpty || !result.updated.isEmpty {
            Log.info("security: matcher revision \(Matcher.revision) re-check: \(result.checked) checked, \(result.notAffected.count) not affected (ignored), \(result.updated.count) fix data updated")
            emit(.findingsChanged)
        }
        return result
    }

    /// "Not affected: GHSA's ranges put 1.1.21 outside every affected range …".
    static func notAffectedReason(_ f: Finding, rows: [AffectedPackage], on day: String) -> String {
        let curated = rows.filter(\.isCurated).map(\.source.rawValue.localizedUppercase)
        let by = curated.isEmpty ? "The record's ranges" : "\(Array(Set(curated)).sorted().joined(separator: "/"))'s ranges"
        return "Not affected: \(by) put \(f.package) \(f.installed) outside every affected range. Re-checked \(day) when the matcher stopped letting a CNA's one range over every release line override them (matcher revision \(Matcher.revision))."
    }
}
