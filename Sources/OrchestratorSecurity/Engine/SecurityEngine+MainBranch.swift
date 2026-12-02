import Foundation
import OrchestratorCore

// The main branch is the report (one per project, read from git at the
// fetched commit, never the disk), and every checkout is a branch delta
// against it: what its working tree brings in or resolves. A sync fetches
// the branch, rescans when the commit moved, recomputes the project's
// deltas, and asks what became of the fix agents' pull requests.

extension SecurityEngine {
    // MARK: Sync

    /// Resolves (and with `fetch`, fetches) the project's main branch,
    /// stores it, and rescans the report when its commit wasn't scanned yet
    /// (or always with `force`). Deltas are recomputed when the commit moved
    /// or the report was rescanned. Returns the head.
    @discardableResult
    func syncMain(project p: SecurityProject, fetch: Bool, force: Bool) async -> MainBranchHead? {
        guard let main = p.mainCheckout else { return nil }
        guard syncingMain.insert(p.id).inserted else { return db.mainHead(projectID: p.id) }
        defer { syncingMain.remove(p.id) }
        let previous = db.mainHead(projectID: p.id)
        let head = await refreshMainHead(project: p, fetch: fetch)
        let scope = InventoryScope.checkout(projectID: p.id, checkoutPath: main)
        let neverScanned = db.lastScannedAt(scope: scope) == nil
        let rescanned = force || head.needsScan || neverScanned || (head.sha == nil && previous?.sha != nil)
        if rescanned { await rescan(scope: scope) }
        await checkPullRequests(projectID: p.id)
        if rescanned || previous?.sha != head.sha || p.checkouts.contains(where: { deltas[$0] == nil }) {
            // A first computation (no delta yet) stays silent.
            for path in p.checkouts { await refreshDelta(project: p, checkout: path, alert: deltas[path] != nil) }
        }
        return db.mainHead(projectID: p.id)
    }

    /// The head as git sees it now, stored with what the last scan read.
    @discardableResult
    func refreshMainHead(project p: SecurityProject, fetch: Bool) async -> MainBranchHead {
        let previous = db.mainHead(projectID: p.id)
        var head = await inventory.mainHead(projectID: p.id, repo: p.mainCheckout ?? "", pinned: p.defaultBranch, fetch: fetch)
        if previous?.branch == head.branch {
            head.scannedSHA = previous?.scannedSHA
            head.scannedAt = previous?.scannedAt
            if head.fetchedAt == nil { head.fetchedAt = previous?.fetchedAt }
        }
        try? db.putMainHead(head)
        emit(.mainHeadChanged(head))
        return head
    }

    /// Every starred project's main branch: once at start, then every
    /// `mainSyncInterval` (at least a minute). The rest sync on Rescan.
    func mainSyncLoop() -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                for p in await self.projectsProvider.projects() where p.autoScan {
                    if Task.isCancelled { return }
                    // Just synced (a new project at start): not again.
                    if await self.fetchedRecently(p.id) { continue }
                    await self.syncMain(project: p, fetch: true, force: false)
                }
                let interval = await self.settings.mainSyncInterval
                if !(await Self.sleep(max(60, interval))) { return }
            }
        }
    }

    func fetchedRecently(_ projectID: UUID) -> Bool {
        guard let at = db.mainHead(projectID: projectID)?.fetchedAt else { return false }
        return now().timeIntervalSince(at) < 60
    }

    // MARK: Rescan (the button)

    /// Rescan, by hand: fetch, rescan the report even when the commit didn't
    /// move, recompute every checkout's delta; what it did, for the toast.
    public func rescanProject(projectID: UUID) async -> RescanSummary? {
        guard let p = await projectsProvider.projects().first(where: { $0.id == projectID }), let main = p.mainCheckout else { return nil }
        let scope = InventoryScope.checkout(projectID: projectID, checkoutPath: main)
        let live: (Finding) -> Bool = { $0.status == .open || $0.status == .fixing }
        let before = Set(db.findings(scope: scope).filter(live).map(\.id))
        let previousSHA = db.mainHead(projectID: projectID)?.sha
        // The sync may be running already (launch, the loop): wait for it,
        // then rescan anyway.
        while syncingMain.contains(projectID) { _ = await Self.sleep(0.2) }
        let head = await syncMain(project: p, fetch: true, force: true)
        let after = db.findings(scope: scope).filter(live)
        let afterIDs = Set(after.map(\.id))
        let closed = db.findings(scope: scope).filter { before.contains($0.id) && !afterIDs.contains($0.id) && $0.status == .fixed }
        let checked = p.checkouts.compactMap { deltas[$0] }
        return RescanSummary(
            ref: head?.sha == nil ? nil : head?.ref, shortSHA: head?.shortSHA,
            commitChanged: previousSHA != nil && previousSHA != head?.sha, fetchError: head?.error,
            packages: db.inventory(scope: scope).count, lockfiles: db.scannedSources(scope: scope).count,
            newFindings: afterIDs.subtracting(before).count, closedFindings: closed.count, open: after.count,
            branchesChecked: checked.filter { !$0.changes.isEmpty || $0.checkoutPath != main }.count,
            introduced: checked.reduce(0) { $0 + $1.introduced.count })
    }

    // MARK: Branch deltas

    public func checkoutDeltas(projectID: UUID) -> [CheckoutDelta] {
        deltas.values.filter { $0.projectID == projectID }.sorted { $0.checkoutPath < $1.checkoutPath }
    }

    public func checkoutDelta(path: String) -> CheckoutDelta? { deltas[path] }

    /// Recomputes one checkout's delta against main's scanned commit. With
    /// `alert`, what it newly brings in goes to the alert sink (the app
    /// tells the agents working there and posts a notification). Never two
    /// at once per checkout; a change meanwhile runs it once more.
    func refreshDelta(project p: SecurityProject, checkout path: String, alert: Bool) async {
        guard let head = db.mainHead(projectID: p.id), let mainCommit = head.scannedSHA ?? head.sha else { return }
        guard deltaRunning.insert(path).inserted else {
            deltaAgain.insert(path)
            return
        }
        defer { deltaRunning.remove(path) }
        let previous = deltas[path]
        var delta = CheckoutDelta(projectID: p.id, checkoutPath: path, branch: previous?.branch, mainRef: head.ref, checkedAt: now())
        do {
            let changes = try await inventory.checkoutChanges(checkout: path, mainCommit: mainCommit)
            delta.branch = changes.branch
            delta.base = changes.set.base
            delta.changes = changes.set.changes
            delta.problems = changes.set.problems.map { "\($0.source): \($0.message)" }
            let assessed = await assess(changes: changes.set.changes, projectID: p.id, checkout: path)
            delta.introduced = assessed.introduced
            delta.resolves = resolvedMainFindings(changes: changes.set.changes, stillAffected: assessed.toKeys, projectID: p.id, main: p.mainCheckout)
        } catch {
            delta.error = (error as? LockfileParseError).map { "\($0)" } ?? error.localizedDescription
        }
        deltas[path] = delta
        emit(.checkoutDelta(path: path, delta))
        // Only starred projects alert; the rest are looked at by hand.
        if alert, p.autoScan, let previous {
            let seen = Set(previous.introduced.map(CheckoutDelta.key))
            let fresh = delta.introduced.filter { !seen.contains(CheckoutDelta.key($0)) && !$0.possible }
            if !fresh.isEmpty {
                let s = settings
                let cves = Dictionary(db.summaries(ids: Array(Set(fresh.compactMap(\.cveID)))).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let notify = fresh.contains { f in
                    let cve = f.cveID.flatMap { cves[$0] }
                    return cve?.isKEV == true || s.effectiveSeverity(cve?.severity) >= .high
                }
                await alertSink.deliverBranch(BranchAlert(project: p, delta: delta, new: fresh, cves: cves, notify: notify))
            }
        }
        if deltaAgain.remove(path) != nil {
            deltaRunning.remove(path)
            await refreshDelta(project: p, checkout: path, alert: alert)
        }
    }

    /// The known vulnerabilities of each incoming version (the store's
    /// records, then live OSV, which wins for a CVE both name), minus those
    /// the version it replaces already had: what the checkout introduces.
    /// `toKeys` is every vulnerability the new versions have, per change.
    func assess(changes: [DependencyChange], projectID: UUID, checkout: String) async -> (introduced: [Finding], toKeys: [String: Set<String>]) {
        let scope = InventoryScope.checkout(projectID: projectID, checkoutPath: checkout)
        let incoming = changes.filter { $0.to != nil && $0.ecosystem != .dockerImage }
        guard !incoming.isEmpty else { return ([], [:]) }
        func item(_ c: DependencyChange, _ version: String) -> InventoryItem {
            InventoryItem(scope: scope, source: c.source, ecosystem: c.ecosystem, name: c.name, version: version, direct: c.direct, depPath: c.depPath)
        }
        let moved = incoming.filter { $0.from != nil }
        let items = incoming.map { item($0, $0.to!) } + moved.map { item($0, $0.from!) }
        let perItem = await vulnerabilities(of: items)
        var fromKeys: [String: Set<String>] = [:]
        for (c, found) in zip(moved, perItem.dropFirst(incoming.count)) {
            fromKeys[Self.changeKey(c)] = Set(found.map { $0.cveID ?? $0.vulnID })
        }
        var introduced: [Finding] = []
        var toKeys: [String: Set<String>] = [:]
        var seen = Set<String>()
        for (c, found) in zip(incoming, perItem.prefix(incoming.count)) {
            toKeys[Self.changeKey(c)] = Set(found.map { $0.cveID ?? $0.vulnID })
            let had = fromKeys[Self.changeKey(c)] ?? []
            for f in found where !had.contains(f.cveID ?? f.vulnID) && seen.insert(CheckoutDelta.key(f)).inserted {
                introduced.append(f)
            }
        }
        for cve in Set(introduced.compactMap(\.cveID)) where db.summary(id: cve) == nil { await ensureRecord(cveID: cve, from: nil) }
        let summaries = Dictionary(db.summaries(ids: Array(Set(introduced.compactMap(\.cveID)))).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let s = settings
        introduced.sort { a, b in
            let ca = a.cveID.flatMap { summaries[$0] }, cb = b.cveID.flatMap { summaries[$0] }
            if (ca?.isKEV ?? false) != (cb?.isKEV ?? false) { return ca?.isKEV ?? false }
            let sa = s.effectiveSeverity(ca?.severity), sb = s.effectiveSeverity(cb?.severity)
            if sa != sb { return sa > sb }
            return (a.package, a.vulnID) < (b.package, b.vulnID)
        }
        return (introduced, toKeys)
    }

    /// Per item, in order: its findings from the store's records and live
    /// OSV (OSV wins for a CVE both name). Nothing is stored.
    func vulnerabilities(of items: [InventoryItem]) async -> [[Finding]] {
        var out = [[Finding]](repeating: [], count: items.count)
        let store = fastPathFromStore(items: items)
        for (i, item) in items.enumerated() {
            out[i] = store.filter { $0.ecosystem == item.ecosystem && $0.package.lowercased() == item.name.lowercased() && $0.installed == item.version }
        }
        if settings.osv.enabled, let live = try? await checkPackagesLive(items) {
            for (i, vulns) in live.enumerated() where !vulns.isEmpty {
                let osvFindings = Matcher.osvFindings(for: items[i], vulns: vulns, now: now())
                out[i] = Matcher.merge(osv: osvFindings, cna: out[i])
            }
        }
        for i in out.indices {
            var seen = Set<String>()
            out[i] = out[i].filter { seen.insert($0.vulnID).inserted }
        }
        return out
    }

    /// Main's live findings a checkout's changes resolve: the package moved
    /// off (or dropped) the installed version and the new version doesn't
    /// have the vulnerability.
    func resolvedMainFindings(changes: [DependencyChange], stillAffected: [String: Set<String>], projectID: UUID, main: String?) -> [String] {
        guard let main else { return [] }
        let live = db.findings(scope: .checkout(projectID: projectID, checkoutPath: main)).filter { $0.status == .open || $0.status == .fixing }
        guard !live.isEmpty else { return [] }
        var out: [String] = []
        for f in live {
            let moved = changes.filter { c in
                c.ecosystem == f.ecosystem && c.name.lowercased() == f.package.lowercased() && c.from == f.installed
            }
            guard !moved.isEmpty else { continue }
            let resolved = moved.allSatisfy { c in
                c.to == nil || !(stillAffected[Self.changeKey(c)] ?? []).contains(f.cveID ?? f.vulnID)
            }
            if resolved { out.append(f.id) }
        }
        return out
    }

    static func changeKey(_ c: DependencyChange) -> String {
        "\(c.ecosystem.rawValue)|\(c.name.lowercased())|\(c.from ?? "")|\(c.to ?? "")"
    }

    // MARK: Pull requests

    /// `cve_fix_opened`: the fix agent opened a pull request into main.
    /// The finding stays `fixing` with the link; it closes when a scan of
    /// main no longer has the version.
    @discardableResult
    public func recordFixPR(findingID: String, url: String) async throws -> Finding {
        guard let f = db.finding(id: findingID) else { throw SecurityEngineError.unknownFinding(findingID) }
        guard f.status == .open || f.status == .fixing else {
            throw SecurityEngineError.notFixable("the finding is \(f.status.rawValue), not open")
        }
        try db.setFindingPR(id: findingID, url: url)
        emit(.findingsChanged)
        return db.finding(id: findingID) ?? f
    }

    /// A fix agent's pull request that was closed without merging sends
    /// its finding back to `open` (no automatic retry this run). Merged
    /// ones wait for the next scan of main to close them.
    func checkPullRequests(projectID: UUID) async {
        guard let pullRequests else { return }
        for f in db.findings(projectID: projectID, status: .fixing) {
            guard let url = f.prURL, await pullRequests.state(url: url) == .closed else { continue }
            await clearAgent(findingID: f.id)
        }
    }
}
