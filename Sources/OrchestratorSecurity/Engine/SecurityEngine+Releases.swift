import Foundation

// The outdated-dependency check (`Outdated/CLAUDE.md`): the registries'
// newest stable release of every tracked package (direct dependencies and
// SwiftPM pins) of the starred projects' main reports, kept in
// `package_releases`. The Outdated view and `cve_outdated` join it with the
// inventory at query time, so nothing here writes findings.

extension SecurityEngine {
    /// The `releases` loop's pass: every tracked package of a starred
    /// project whose answer is older than the interval (all of them when
    /// `force`), then one notification per project for releases that came
    /// out since the last answer (Settings ▸ Security ▸ release alerts).
    public func releasesPass(force: Bool = false) async {
        guard !runningSources.contains(.releases) else { return }
        setRunning(.releases, true)
        let interval = settings.releases.interval
        let projects = await projectsProvider.projects().filter(\.autoScan)
        var scopes: [(SecurityProject, InventoryScope)] = []
        var all = Set<PackageKey>()
        for p in projects {
            guard let main = p.mainCheckout else { continue }
            let scope = InventoryScope.checkout(projectID: p.id, checkoutPath: main)
            scopes.append((p, scope))
            all.formUnion(db.trackedPackages(scope: scope))
        }
        let stored = db.releases(all)
        // A little slack, so a pass that ran a few minutes late doesn't
        // leave half the packages for the next one.
        let cutoff = now().addingTimeInterval(-interval * 0.9)
        let due = all.filter { force || (stored[$0].map { $0.checkedAt < cutoff } ?? true) }.sorted()
        let results = await registry.latest(due)

        var released: [PackageKey: UpdateKind] = [:]
        for r in results {
            let key = PackageKey(ecosystem: r.ecosystem, name: r.name)
            if let new = r.latest, let old = stored[key]?.latest, new != old,
               let step = Outdated.kind(installed: old, latest: new, ecosystem: r.ecosystem, moved: r.movedTo != nil && stored[key]?.movedTo != r.movedTo) {
                released[key] = step
            }
            try? db.putRelease(r)
        }
        if !released.isEmpty { await deliverReleaseAlerts(released, scopes: scopes) }

        let failed = results.filter { $0.latest == nil }
        // Every read failing is the network, not the packages: retry sooner.
        let error = !results.isEmpty && failed.count == results.count ? (failed.first?.error ?? "registries unreachable") : nil
        scheduleNext(.releases, in: error == nil ? interval : min(interval, 3600), error: error, ok: error == nil)
        setRunning(.releases, false)
        if !results.isEmpty { emit(.findingsChanged) }
    }

    /// One scope's packages, now: the ones never asked (or stale when
    /// `force`, the Outdated view's Check now). Silent: no alerts.
    public func checkReleases(scope: InventoryScope, force: Bool) async {
        guard releaseChecks.insert(scope).inserted else { return }
        defer { releaseChecks.remove(scope) }
        let keys = db.trackedPackages(scope: scope)
        let stored = db.releases(keys)
        let cutoff = now().addingTimeInterval(-settings.releases.interval * 0.9)
        let due = keys.filter { key in
            guard let r = stored[key] else { return true }
            return force ? true : (r.latest == nil && r.checkedAt < cutoff)
        }.sorted()
        guard !due.isEmpty else { return }
        for r in await registry.latest(due) { try? db.putRelease(r) }
        emit(.findingsChanged)
    }

    /// One digest per starred project whose main report still installs an
    /// older version of a package that just released, when the release's
    /// own step (old latest → new latest) is loud enough.
    private func deliverReleaseAlerts(_ released: [PackageKey: UpdateKind], scopes: [(SecurityProject, InventoryScope)]) async {
        let level = settings.releaseAlerts
        guard level != .off else { return }
        for (project, scope) in scopes {
            let fresh = db.outdatedReport(scope: scope).packages.filter { p in
                guard let step = released[PackageKey(ecosystem: p.ecosystem, name: p.name)] else { return false }
                return level.notifies(step)
            }
            guard !fresh.isEmpty else { continue }
            await alertSink.deliverReleases(ReleaseAlert(project: project, packages: fresh))
        }
    }
}

extension SecurityEngine {
    public struct UpgradeLaunchError: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// Upgrade with agent: fetch main, write the brief for `packages`, and
    /// spawn an agent in a fresh worktree forked from it (the launcher's
    /// `launchUpgrade`). The agent's session id.
    public func startUpgrade(projectID: UUID, packages: [OutdatedPackage]) async throws -> UUID {
        guard !packages.isEmpty else { throw UpgradeLaunchError(message: "nothing to upgrade") }
        guard let launcher else { throw UpgradeLaunchError(message: "agents cannot be started here") }
        guard let project = await projectsProvider.projects().first(where: { $0.id == projectID }) else {
            throw UpgradeLaunchError(message: "the project is no longer open")
        }
        let head = await refreshMainHead(project: project, fetch: true)
        let brief = UpgradeBrief.text(packages: packages, target: FixBrief.Target(head: head))
        return try await launcher.launchUpgrade(projectID: projectID, brief: brief, hint: UpgradeBrief.worktreeDirectoryName(packages),
                                                title: UpgradeBrief.title(packages), base: head)
    }
}
