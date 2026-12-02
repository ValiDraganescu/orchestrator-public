import Foundation
import OrchestratorCore

// What the `cve_*` control handlers and the Doctor need from the engine
// (`SecurityHandlerHooks`, `SecurityDoctorChecks`): the same paths the UI
// uses, so a report asked by an agent counts against the Settings budget,
// a package check reuses the advisory cache, and an ignore refreshes the
// views.

extension SecurityEngine {
    /// `SecurityHandlerHooks.fieldReport`: the cached report, or a run when
    /// `refresh` is set or nothing is cached, within today's budget (over
    /// budget → `CommandError` naming the spend).
    public func fieldReport(cveID: String, refresh: Bool) async throws -> FieldReport? {
        if !refresh, let cached = db.fieldReport(cveID: cveID) { return cached }
        guard db.summary(id: cveID) != nil else {
            throw CommandError("\(cveID) is not in the local store, so there is nothing to ask Grok about; cve_search or cve_get first")
        }
        switch await requestFieldReport(cveID: cveID, force: false) {
        case .ran(let report):
            return report
        case .overBudget(let budget):
            throw CommandError(String(format: "daily field-report budget spent ($%.2f of $%.2f today); try again tomorrow or raise it in Settings → Security",
                                      budget.spentTodayUSD, budget.dailyUSD))
        case .failed(let why):
            throw CommandError(why)
        }
    }

    /// `SecurityHandlerHooks.checkPackageLive`: OSV's advisories for one
    /// package version, each through the `advisories` cache (Amazon Linux:
    /// the ALAS advisories that still affect it).
    public func checkPackageLive(ecosystem: Ecosystem, name: String, version: String) async throws -> [OSVVulnerability] {
        if ecosystem.isAmazonLinux {
            let release = String(ecosystem.rawValue.dropFirst("Amazon Linux:".count))
            let scheme = ecosystem.versionScheme
            return (await amazonAdvisories(release: release)?[name] ?? []).filter { v in
                v.affected.contains { $0.package == name && $0.affects(version: version, scheme: scheme) }
            }
        }
        let hits = try await osv.queryBatch(OSVQuery.queries(ecosystem: ecosystem, name: name, version: version)).flatMap { $0 }
        var out: [OSVVulnerability] = []
        var seen = Set<String>()
        for hit in hits where seen.insert(hit.id).inserted {
            if let v = await advisory(for: hit) { out.append(v) }
        }
        return out
    }

    /// `SecurityHandlerHooks.checkPackagesLive`: the same for many package
    /// versions at once (`cve_check_changes`): one `querybatch` for all of
    /// them, each hit through the `advisories` cache; Amazon Linux rows
    /// from ALAS. Results in `items` order.
    public func checkPackagesLive(_ items: [InventoryItem]) async throws -> [[OSVVulnerability]] {
        var out = [[OSVVulnerability]](repeating: [], count: items.count)
        for (i, item) in items.enumerated() where item.ecosystem.isAmazonLinux {
            out[i] = try await checkPackageLive(ecosystem: item.ecosystem, name: item.name, version: item.version)
        }
        let queried = items.enumerated().flatMap { i, item in OSVQuery.queries(for: item).map { (i, $0) } }
        guard !queried.isEmpty else { return out }
        let hits = try await osv.queryBatch(queried.map(\.1))
        var cache: [String: OSVVulnerability] = [:]
        for ((i, _), list) in zip(queried, hits) {
            for hit in list where !out[i].contains(where: { $0.id == hit.id }) {
                if let v = cache[hit.id] {
                    out[i].append(v)
                } else if let v = await advisory(for: hit) {
                    cache[hit.id] = v
                    out[i].append(v)
                }
            }
        }
        return out
    }

    /// `SecurityDoctorChecks.lockfileProblems`: the last scan's problems of
    /// every scope, with project names.
    public func lockfileProblems() async -> [LockfileProblem] {
        let names = Dictionary((await projectsProvider.projects()).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return db.lockfileProblems(projectNames: names)
    }
}

extension SecurityStore {
    public func fieldReport(cveID: String, refresh: Bool) async throws -> FieldReport? {
        try await engine.fieldReport(cveID: cveID, refresh: refresh)
    }

    public func checkPackageLive(ecosystem: Ecosystem, name: String, version: String) async throws -> [OSVVulnerability] {
        try await engine.checkPackageLive(ecosystem: ecosystem, name: name, version: version)
    }

    public func lockfileProblems() async -> [LockfileProblem] {
        await engine.lockfileProblems()
    }

    /// The hooks for `SecurityControlHandlers.make(database:hooks:)`, bound
    /// to this store; the app supplies the two terminal-store lookups.
    public func handlerHooks(callerCwd: @escaping @MainActor @Sendable (UUID) -> String?,
                             projectCheckouts: @escaping @MainActor @Sendable (UUID) -> [String]) -> SecurityHandlerHooks {
        let engine = self.engine
        return SecurityHandlerHooks(
            callerCwd: callerCwd,
            projectCheckouts: projectCheckouts,
            fieldReport: { cveID, refresh in try await engine.fieldReport(cveID: cveID, refresh: refresh) },
            checkPackageLive: { ecosystem, name, version in try await engine.checkPackageLive(ecosystem: ecosystem, name: name, version: version) },
            checkPackagesLive: { items in try await engine.checkPackagesLive(items) },
            ignore: { findingID, reason, reviewInDays in await engine.ignore(findingID: findingID, reason: reason, reviewInDays: reviewInDays) },
            mitigate: { findingID, note, checkout in try await engine.mitigate(findingID: findingID, note: note, checkout: checkout) },
            fixOpened: { findingID, url in _ = try await engine.recordFixPR(findingID: findingID, url: url) },
            checkoutDelta: { path in await engine.checkoutDelta(path: path) },
            checkReleases: { scope in await engine.checkReleases(scope: scope, force: true) })
    }

    /// The Doctor checks over this store's database, scan problems and
    /// Settings budget (`DoctorRegistry.shared.register(...)`).
    public func doctorChecks() -> [DoctorCheck] {
        let engine = self.engine
        let database = self.database
        let settings = self.settingsBox
        return SecurityDoctorChecks.all(database: { database },
                                        lockfileProblems: { await engine.lockfileProblems() },
                                        dailyBudgetUSD: { settings.value.fieldReportDailyBudgetUSD })
    }
}
