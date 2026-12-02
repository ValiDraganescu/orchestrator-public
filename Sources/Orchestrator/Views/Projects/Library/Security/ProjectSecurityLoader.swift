import Foundation
import OrchestratorCore
import OrchestratorSecurity

/// Builds `ProjectSecurityModel` from `SecurityStore`: the project's one
/// report (its main checkout's scope, read from the main branch) with its
/// inventory, lockfiles and scan report, the CVE summaries and field
/// reports behind the findings, and every checkout's branch delta. Reads
/// run off main; the result is a value.
@MainActor
enum ProjectSecurityLoader {
    static func load(store: SecurityStore, root: RootProject, requested: Set<String>) async -> ProjectSecurityModel {
        let checkout = root.cwd
        let inventoryScope = InventoryScope.checkout(projectID: root.id, checkoutPath: checkout)
        let head = store.mainHeads[root.id]
        let deltas = store.deltas(projectID: root.id, mainCheckout: checkout)

        let findings = await store.findings(projectID: root.id, checkout: checkout, includeClosed: false)
        let inventory = await store.inventory(scope: inventoryScope)
        let lockfiles = await store.lockfiles(scope: inventoryScope)
        let report = await store.scanReport(scope: inventoryScope)
        let outdated = await store.outdated(projectID: root.id, mainCheckout: checkout)
        let db = store.database
        let introduced = deltas.flatMap(\.introduced)
        let cveIDs = Array(Set((findings + introduced).compactMap(\.cveID)))
        let summaries = await Task.detached { Dictionary(db.summaries(ids: cveIDs).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }.value
        let reportIDs = Array(Set(findings.compactMap(\.cveID)))
        let reports = await Task.detached { Dictionary(reportIDs.compactMap { id in db.fieldReport(cveID: id).map { (id, $0) } }, uniquingKeysWith: { first, _ in first }) }.value
        // One advisory can be filed once per package/version (GO-… on three x/crypto versions), so dedupe first.
        let advisoryIDs = Array(Set((findings + introduced).filter { $0.cveID == nil }.map(\.vulnID)))
        let advisories = await Task.detached {
            Dictionary(advisoryIDs.compactMap { id in db.advisory(id: id).map { (id, $0.summary) } }, uniquingKeysWith: { first, _ in first })
        }.value

        var model = ProjectSecurityModel(checkoutLabel: reportLabel(head), scannedAt: report.scannedAt,
                                         scanReason: report.scannedAt == nil ? nil : "last scan")
        model.parseProblems = report.problems.map { "\($0.source): \($0.message)" }
        model.outdated = outdated

        let live = findings.filter { $0.status == .open || $0.status == .fixing }
        model.openCount = live.count
        model.criticalCount = live.filter { $0.cveID.flatMap { summaries[$0]?.severity } == .critical }.count
        model.kevCount = live.filter { $0.cveID.flatMap { summaries[$0]?.isKEV } ?? false }.count
        model.noFixCount = live.filter(\.noFix).count
        model.dependencyCount = inventory.count
        model.directCount = inventory.filter(\.direct).count
        if let oldest = live.min(by: { $0.firstSeenAt < $1.firstSeenAt }) {
            model.oldestOpenAt = oldest.firstSeenAt
            model.oldestOpenPackage = "\(oldest.package) \(oldest.installed)"
        }
        let ignored = findings.filter { $0.status == .ignored }
        model.ignoredCount = ignored.count
        model.mitigatedCount = findings.filter { $0.status == .mitigated }.count
        model.nextReviewAt = ignored.compactMap(\.reviewAt).min()

        let names = SecurityProjectNames(roots: [root])
        model.branches = deltas.map { delta in
            let isMain = delta.checkoutPath == checkout
            let label = delta.branch ?? (isMain ? "main checkout" : names.checkoutLabel(.checkout(projectID: root.id, checkoutPath: delta.checkoutPath)))
            return BranchDeltaRow(delta: delta, label: label, isMainCheckout: isMain,
                                  introduced: delta.introduced.map { ProjectFindingRow(finding: $0, cve: $0.cveID.flatMap { summaries[$0] }, advisorySummary: advisories[$0.vulnID]) })
        }
        model.findings = findings.map { f in
            var row = ProjectFindingRow(finding: f, cve: f.cveID.flatMap { summaries[$0] }, advisorySummary: advisories[f.vulnID])
            row.resolvedIn = model.branches.filter { $0.delta.resolves.contains(f.id) }.map(\.label)
            if f.noFix { row.fixRecheckedAt = f.lastSeenAt }
            if let cve = f.cveID {
                if requested.contains(cve) { row.fieldReport = .running }
                else if let r = reports[cve] { row.fieldReport = .ready(r) }
            }
            return row
        }
        let openByPackage = Dictionary(grouping: live, by: { "\($0.ecosystem.rawValue)|\($0.package)|\($0.installed)" })
        model.dependencies = inventory
            .sorted { a, b in a.direct != b.direct ? a.direct : a.name.lowercased() < b.name.lowercased() }
            .map { ProjectDependencyRow(item: $0, openFindings: openByPackage["\($0.ecosystem.rawValue)|\($0.name)|\($0.version)"]?.count ?? 0) }
        model.lockfiles = lockfiles.map { ScannedLockfile(path: $0.source, ecosystem: $0.ecosystem, packageCount: $0.count) }
        return model
    }

    /// "origin/main @ 3f2a1c9" (the commit the report read), or "main
    /// checkout" when the project has no git.
    static func reportLabel(_ head: MainBranchHead?) -> String {
        guard let head, head.sha != nil else { return "main checkout" }
        let sha = (head.scannedSHA ?? head.sha).map { String($0.prefix(7)) }
        return sha.map { "\(head.ref) @ \($0)" } ?? head.ref
    }
}
