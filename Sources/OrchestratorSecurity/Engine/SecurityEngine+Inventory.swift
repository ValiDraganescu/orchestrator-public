import Foundation
import OrchestratorCore

// Inventory changes (spec §8, §8b): a scan replaces the scope's rows per
// source, the changed rows go to OSV `querybatch` (advisories cached by
// `modified`) and through the fast path against the records already in
// the store, the matcher's findings are upserted, and findings whose
// version left the inventory close. Once a day every row is re-asked, and
// no-fix findings re-ask every 6 h.

extension SecurityEngine {
    // MARK: Rescan

    /// A checkout asked to rescan: the project's main checkout rescans the
    /// report (at main's commit); any other checkout recomputes its delta.
    public func rescan(projectID: UUID, checkoutPath: String) async {
        guard let p = await projectsProvider.projects().first(where: { $0.id == projectID }) else { return }
        if checkoutPath == p.mainCheckout {
            await rescan(scope: .checkout(projectID: projectID, checkoutPath: checkoutPath))
        } else {
            await refreshDelta(project: p, checkout: checkoutPath, alert: true)
        }
    }

    public func rescanThisMac() async {
        await rescan(scope: .thisMac)
    }

    public func rescanAll() async {
        for p in await projectsProvider.projects() {
            await syncMain(project: p, fetch: true, force: true)
        }
        if settings.thisMac.enabled { await rescanThisMac() }
    }

    /// Scans one scope and applies the result. A project's scope is its
    /// main branch: read from git at the head's commit (the disk only when
    /// the project has no git). A scope already scanning is scanned once
    /// more when the running scan ends, never twice at once.
    public func rescan(scope: InventoryScope) async {
        if scanning.contains(scope) {
            scanAgain.insert(scope)
            return
        }
        scanning.insert(scope)
        defer { scanning.remove(scope) }
        emit(.scanning(scope, .reading))
        let scan: InventoryScan
        var commit: String?
        switch scope {
        case .checkout(let projectID, let path):
            commit = db.mainHead(projectID: projectID)?.sha
            if let commit {
                scan = await inventory.scan(projectID: projectID, checkoutPath: path, commit: commit)
            } else {
                scan = await inventory.scan(projectID: projectID, checkoutPath: path)
            }
        case .thisMac:
            setRunning(.thisMac, true)
            scan = await inventory.scanThisMac()
        }
        await apply(scan: scan, scope: scope)
        if case .checkout(let projectID, _) = scope, var head = db.mainHead(projectID: projectID) {
            head.scannedSHA = commit
            head.scannedAt = now()
            try? db.putMainHead(head)
            emit(.mainHeadChanged(head))
        }
        if scope == .thisMac {
            scheduleNext(.thisMac, in: settings.thisMac.interval, error: scan.problems.first?.message, ok: scan.problems.isEmpty)
            setRunning(.thisMac, false)
        }
        emit(.scanning(scope, nil))
        // New direct dependencies get their latest release at once (no
        // alert: first sight); the rest wait for the registry pass.
        if case .checkout = scope, settings.releases.enabled {
            Task { await self.checkReleases(scope: scope, force: false) }
        }
        if scanAgain.remove(scope) != nil {
            scanning.remove(scope)
            await rescan(scope: scope)
        }
    }

    /// The scan's rows replace the scope's inventory per source; rows not
    /// there before are matched; findings whose version left close.
    func apply(scan: InventoryScan, scope: InventoryScope) async {
        let previous = db.inventory(scope: scope)
        let previousKeys = Set(previous.map(Self.rowKey))
        let items = scan.items.filter { $0.scope == scope }
        let bySource = Dictionary(grouping: items, by: \.source)
        let sources = Set(previous.map(\.source)).union(bySource.keys)
        let scannedAt = now()
        do {
            try db.transaction {
                for source in sources.sorted() {
                    try db.replaceInventory(scope: scope, source: source, items: bySource[source] ?? [], scannedAt: scannedAt)
                }
                try db.replaceScanReport(scope: scope, sources: scan.sources, problems: scan.problems, scannedAt: scannedAt)
            }
        } catch {
            Log.info("security: inventory write failed for \(scope): \(error.localizedDescription)")
        }

        let changed = items.filter { !previousKeys.contains(Self.rowKey($0)) }
        if !changed.isEmpty { emit(.scanning(scope, .matching(packages: changed.count))) }
        var produced = changed.isEmpty ? [] : await match(items: changed)

        // Closing (spec §8): per scope, ignored and closed rows untouched.
        let before = db.findings(scope: scope)
        let statusBefore = Dictionary(before.map { ($0.id, $0.status) }, uniquingKeysWith: { first, _ in first })
        for f in Matcher.closing(previous: before, inventory: items, scope: scope, now: scannedAt) {
            guard let old = statusBefore[f.id], old == .open || old == .fixing || old == .mitigated else { continue }
            if f.status == .fixed {
                try? db.closeFinding(id: f.id, at: scannedAt)
            } else {
                try? db.upsertFinding(f)
            }
        }
        applyMitigations(scan.mitigations, scope: scope)
        emit(.inventoryChanged(scope, problems: scan.problems))
        var seen = Set(produced.map(\.id))
        produced += db.findings(scope: scope).filter { ($0.status == .open || $0.status == .fixing) && seen.insert($0.id).inserted }
        await afterFindingsChanged(produced)
    }

    /// The checkout's mitigations file against its findings: an open or
    /// fixing finding the file names goes `mitigated` (note kept current);
    /// a mitigated one the file no longer names goes back to `open`.
    /// Ignored and closed findings are left alone.
    func applyMitigations(_ entries: [Mitigation], scope: InventoryScope) {
        for f in db.findings(scope: scope) {
            let entry = Mitigation.match(entries, finding: f)
            switch (f.status, entry) {
            case (.open, let m?), (.fixing, let m?):
                try? db.mitigateFinding(id: f.id, note: m.note)
            case (.mitigated, let m?):
                if m.note != f.mitigation { try? db.mitigateFinding(id: f.id, note: m.note) }
            case (.mitigated, nil):
                try? db.reopenFinding(id: f.id)
            default:
                break
            }
        }
    }

    /// Mitigate from `cve_mitigate`: the entry goes into the mitigations
    /// file of `checkout` (the agent's worktree, forked from main), to be
    /// committed with the mitigation. The finding reads `mitigated` once
    /// main has the file (a project without git: at once, its main
    /// checkout's disk is the report). Returns the file's absolute path.
    public func mitigate(findingID: String, note: String, checkout: String?) async throws -> String {
        guard let f = db.finding(id: findingID) else { throw SecurityEngineError.unknownFinding(findingID) }
        guard case .checkout(let projectID, let main) = f.scope else {
            throw SecurityEngineError.notFixable("This Mac findings have no checkout to record a mitigation in")
        }
        let target = checkout ?? main
        if target == main, db.mainHead(projectID: projectID)?.sha != nil, checkout == nil {
            throw SecurityEngineError.notFixable("pass the checkout the mitigation is committed in (the report is the main branch's, read from git)")
        }
        let entry = Mitigation(vulnID: f.cveID ?? f.vulnID, ecosystem: f.ecosystem.rawValue, package: f.package,
                               version: f.installed, note: note, mitigatedAt: now())
        let path = try MitigationsFile.upsert(entry, checkoutPath: target)
        await checkoutChanged(target)
        return path
    }

    static func rowKey(_ item: InventoryItem) -> String {
        "\(item.source)|\(item.ecosystem.rawValue)|\(item.name.lowercased())|\(item.version)"
    }

    // MARK: Matching

    /// OSV (path 1) and the store's records (path 2) for the given rows;
    /// OSV wins where both name the same CVE. Returns what was upserted,
    /// as stored.
    func match(items: [InventoryItem]) async -> [Finding] {
        var osvFindings: [Finding] = []
        if settings.osv.enabled {
            osvFindings = await osvMatch(items: items)
            osvFindings += await amazonMatch(items: items)
        }
        // Advisory findings already on file for these scopes also outrank a
        // CNA finding for the same CVE (OSV may be off or unreachable now).
        var existing: [Finding] = []
        for scope in Set(items.map(\.scope)) {
            for f in db.findings(scope: scope) where f.vulnID != f.cveID && (f.status == .open || f.status == .fixing) {
                existing.append(f)
            }
        }
        let cna = fastPathFromStore(items: items)
        let keptCNA = Matcher.merge(osv: osvFindings + existing, cna: cna).filter { $0.vulnID == $0.cveID }
        var out: [Finding] = []
        var seen = Set<String>()
        for f in osvFindings + keptCNA where seen.insert(f.id).inserted {
            try? db.upsertFinding(f)
            if let stored = db.finding(id: f.id) { out.append(stored) }
        }
        return out
    }

    /// `querybatch` for the OSV-indexed rows, every hit's advisory (cached
    /// in `advisories` by `modified`), the matcher's findings, and the
    /// advisories' affected rows stored beside the CVE's own.
    func osvMatch(items: [InventoryItem]) async -> [Finding] {
        let queried = items.flatMap { item in OSVQuery.queries(for: item).map { (item, $0) } }
        guard !queried.isEmpty else { return [] }
        setRunning(.osv, true)
        defer { setRunning(.osv, false) }
        var findings: [Finding] = []
        var cache: [String: OSVVulnerability] = [:]
        var rowsByCVE: [String: [AffectedPackage]] = [:]
        var stubFor: [String: OSVVulnerability] = [:]
        do {
            let hits = try await osv.queryBatch(queried.map(\.1))
            for ((item, _), hitList) in zip(queried, hits) {
                var vulns: [OSVVulnerability] = []
                for hit in hitList {
                    if let cached = cache[hit.id] {
                        vulns.append(cached)
                    } else if let v = await advisory(for: hit) {
                        cache[hit.id] = v
                        vulns.append(v)
                    }
                }
                let mine = Matcher.osvFindings(for: item, vulns: vulns, now: now())
                findings += mine
                let hitIDs = Set(mine.map(\.vulnID))
                for v in vulns where hitIDs.contains(v.id) {
                    guard let cve = v.cveID else { continue }
                    rowsByCVE[cve, default: []] += v.affected
                    if stubFor[cve] == nil { stubFor[cve] = v }
                }
            }
            for (cve, rows) in rowsByCVE {
                await ensureRecord(cveID: cve, from: stubFor[cve])
                try? db.replaceAffected(cveID: cve, rows: rows)
            }
            var state = db.feedState(.osv) ?? FeedState(source: .osv)
            state.lastOKAt = now()
            state.lastError = nil
            try? db.putFeedState(state)
        } catch {
            var state = db.feedState(.osv) ?? FeedState(source: .osv)
            state.lastError = error.localizedDescription
            try? db.putFeedState(state)
            Log.info("security: OSV querybatch failed: \(error.localizedDescription)")
        }
        return findings
    }

    /// Amazon Linux rows against the release's ALAS advisories (OSV has no
    /// Amazon Linux): the same matcher, and the advisories' rows stored
    /// beside the CVE's own as `vendor` rows.
    func amazonMatch(items: [InventoryItem]) async -> [Finding] {
        let rows = items.filter(\.ecosystem.isAmazonLinux)
        guard !rows.isEmpty else { return [] }
        var findings: [Finding] = []
        var rowsByCVE: [String: [AffectedPackage]] = [:]
        var stubFor: [String: OSVVulnerability] = [:]
        for (ecosystem, group) in Dictionary(grouping: rows, by: \.ecosystem) {
            let release = String(ecosystem.rawValue.dropFirst("Amazon Linux:".count))
            guard let index = await amazonAdvisories(release: release) else { continue }
            for item in group {
                let vulns = index[item.name] ?? []
                let mine = Matcher.osvFindings(for: item, vulns: vulns, now: now())
                findings += mine
                let hitIDs = Set(mine.map(\.vulnID))
                for v in vulns where hitIDs.contains(v.id) {
                    if let cve = v.cveID {
                        rowsByCVE[cve, default: []] += v.affected
                        if stubFor[cve] == nil { stubFor[cve] = v }
                    } else if db.advisory(id: v.id) == nil {
                        let raw = (try? JSONEncoder().encode(v)) ?? Data()
                        try? db.upsertAdvisory(StoredAdvisory(id: v.id, aliases: v.aliases, modifiedAt: v.modified, summary: v.summary, rawJSON: raw))
                    }
                }
            }
        }
        for (cve, rows) in rowsByCVE {
            await ensureRecord(cveID: cve, from: stubFor[cve])
            try? db.replaceAffected(cveID: cve, rows: rows)
        }
        return findings
    }

    /// One release's ALAS advisories by package name, fetched at most every
    /// 6 h (about 2 MB compressed); the last good copy when a refresh fails.
    func amazonAdvisories(release: String) async -> [String: [OSVVulnerability]]? {
        if let cached = amazonIndex[release], now().timeIntervalSince(cached.fetchedAt) < 6 * 3600 { return cached.byPackage }
        do {
            let all = try await amazon.advisories(release: release)
            var byPackage: [String: [OSVVulnerability]] = [:]
            for v in all {
                for name in Set(v.affected.compactMap(\.package)) { byPackage[name, default: []].append(v) }
            }
            amazonIndex[release] = (now(), byPackage)
            return byPackage
        } catch {
            Log.info("security: Amazon Linux \(release) advisories not fetched: \(error.localizedDescription)")
            var state = db.feedState(.osv) ?? FeedState(source: .osv)
            state.lastError = "Amazon Linux \(release) advisories: \(error.localizedDescription)"
            try? db.putFeedState(state)
            return amazonIndex[release]?.byPackage
        }
    }

    /// The advisory from the cache when its `modified` matches the hit's,
    /// else fetched and cached. nil when it cannot be fetched.
    func advisory(for hit: OSVHit) async -> OSVVulnerability? {
        if let cached = db.advisory(id: hit.id), let m = cached.modifiedAt, let h = hit.modified, abs(m.timeIntervalSince(h)) < 1,
           let v = try? JSONDecoder().decode(OSVVulnerability.self, from: cached.rawJSON) {
            return v
        }
        do {
            let v = try await osv.vulnerability(hit.id)
            let raw = (try? JSONEncoder().encode(v)) ?? Data()
            try db.upsertAdvisory(StoredAdvisory(id: v.id, aliases: v.aliases, modifiedAt: v.modified, summary: v.summary, rawJSON: raw))
            return v
        } catch {
            Log.info("security: OSV vuln \(hit.id) not fetched: \(error.localizedDescription)")
            return nil
        }
    }

    /// `affected` rows reference `records`: a CVE OSV knows but the feed
    /// has not delivered yet is fetched from CVE Services, else stored as
    /// a stub from the advisory so the finding has a record to show.
    func ensureRecord(cveID: String, from vuln: OSVVulnerability?) async {
        guard db.summary(id: cveID) == nil else { return }
        do {
            let record = try await cveFeed.fetchRecord(id: cveID)
            try db.upsert(record, now: now())
        } catch {
            let summary = CVESummary(id: cveID, publishedAt: vuln?.published, updatedAt: vuln?.modified, title: vuln?.summary ?? "",
                                     summary: vuln?.details ?? "", cvssScore: vuln?.cvssScore, cvssVector: vuln?.cvssVector,
                                     severity: vuln?.severity, references: vuln?.references ?? [])
            try? db.upsert(CVERecord(summary: summary, affected: [], raw: Data()), now: now())
        }
    }

    /// Path 2 for rows that just appeared: the store's affected rows that
    /// name them (by package, product, repo name, or Nix / Homebrew alias),
    /// evaluated by the matcher.
    func fastPathFromStore(items: [InventoryItem]) -> [Finding] {
        var names = Set<String>()
        for item in items {
            names.insert(item.name)
            let components = item.name.split(separator: "/").map(String.init)
            if let last = components.last {
                names.insert(last.hasSuffix(".git") ? String(last.dropLast(4)) : last)
            }
            if components.count >= 2 {
                let repo = components.suffix(2).joined(separator: "/")
                names.insert(repo.hasSuffix(".git") ? String(repo.dropLast(4)) : repo)
            }
            if item.ecosystem == .nix || item.ecosystem == .homebrew {
                for cpe in NixAliases.cpeProducts(for: item.name, ecosystem: item.ecosystem) { names.insert(cpe.product) }
            }
        }
        let rows = db.affected(packageNames: Array(names))
        guard !rows.isEmpty else { return [] }
        let byCVE = Dictionary(grouping: rows, by: \.cveID)
        var out: [Finding] = []
        for cve in db.summaries(ids: Array(byCVE.keys)) {
            let affected = (byCVE[cve.id] ?? []).map(\.package)
            out += Matcher.fastPathFindings(cve: cve, affected: affected, inventory: items, fieldReport: db.fieldReport(cveID: cve.id), now: now())
        }
        return out
    }

    // MARK: Re-queries

    /// Asks OSV again for the inventory rows behind the given findings
    /// (a no-fix finding whose record moved, or the 6 h re-check).
    @discardableResult
    func requeryOSV(findings: [Finding]) async -> [Finding] {
        guard settings.osv.enabled else { return [] }
        var items: [InventoryItem] = []
        var seen = Set<String>()
        for scope in Set(findings.map(\.scope)) {
            let wanted = Set(findings.filter { $0.scope == scope }.map { "\($0.ecosystem.rawValue)|\($0.package.lowercased())|\($0.installed)" })
            for item in db.inventory(scope: scope) where wanted.contains("\(item.ecosystem.rawValue)|\(item.name.lowercased())|\(item.version)") {
                if seen.insert(Self.rowKey(item) + "|\(scope)").inserted { items.append(item) }
            }
        }
        guard !items.isEmpty else { return [] }
        return await match(items: items)
    }

    /// The daily full `querybatch` over every row, and the 6 h no-fix
    /// re-query, each when due (both timestamps in `feed_state(osv).cursor`).
    public func osvMaintenancePass(force: Bool = false) async {
        var marks = OSVMarks(db.feedState(.osv)?.cursor)
        let s = settings
        let t = now()
        var produced: [Finding] = []
        if force || t.timeIntervalSince(marks.fullPassAt ?? .distantPast) >= s.osv.interval {
            let all = db.allInventory()
            if !all.isEmpty { produced += await match(items: all) }
            marks.fullPassAt = t
        }
        if force || t.timeIntervalSince(marks.noFixAt ?? .distantPast) >= s.noFixRequeryInterval {
            // Mitigated findings keep asking too: the operator wants to know
            // when a real fix ships.
            let noFix = (liveFindings() + db.findings(status: .mitigated)).filter(\.noFix)
            if !noFix.isEmpty { produced += await requeryOSV(findings: noFix) }
            marks.noFixAt = t
        }
        var state = db.feedState(.osv) ?? FeedState(source: .osv)
        state.cursor = marks.encoded
        let nextFull = (marks.fullPassAt ?? t).addingTimeInterval(s.osv.interval)
        let nextNoFix = (marks.noFixAt ?? t).addingTimeInterval(s.noFixRequeryInterval)
        state.nextDueAt = min(nextFull, nextNoFix)
        try? db.putFeedState(state)
        emit(.feedStatus(.osv, feedStatus(.osv)))
        if !produced.isEmpty { await afterFindingsChanged(produced) }
    }

    /// `feed_state(osv).cursor`: `full=<unix>;nofix=<unix>`.
    struct OSVMarks {
        var fullPassAt: Date?
        var noFixAt: Date?

        init(_ cursor: String?) {
            for part in (cursor ?? "").split(separator: ";") {
                let kv = part.split(separator: "=", maxSplits: 1)
                guard kv.count == 2, let t = Double(kv[1]) else { continue }
                if kv[0] == "full" { fullPassAt = Date(timeIntervalSince1970: t) }
                if kv[0] == "nofix" { noFixAt = Date(timeIntervalSince1970: t) }
            }
        }

        var encoded: String {
            var parts: [String] = []
            if let fullPassAt { parts.append("full=\(fullPassAt.timeIntervalSince1970)") }
            if let noFixAt { parts.append("nofix=\(noFixAt.timeIntervalSince1970)") }
            return parts.joined(separator: ";")
        }
    }
}
