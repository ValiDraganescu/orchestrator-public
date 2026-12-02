import Foundation
import OrchestratorCore

// The feed passes (spec §6): CVE List → fast path + watchlist + no-fix
// re-query; KEV → escalation + auto-fix; EPSS / NVD enrichment for the
// CVEs of open findings.

extension SecurityEngine {
    // MARK: CVE List

    /// One deltaLog poll; the changed records run through the fast path.
    @discardableResult
    public func cveListPass() async -> CVEFeed.PassResult {
        setRunning(.cveList, true)
        defer { setRunning(.cveList, false) }
        let result = await cveFeed.poll()
        if let error = result.error {
            scheduleNext(.cveList, in: result.nextDelay, error: error)
        } else {
            scheduleNext(.cveList, in: settings.cveList.interval, ok: true)
        }
        if !result.changedIDs.isEmpty { await recordsChanged(ids: result.changedIDs) }
        return result
    }

    /// Records the feed just upserted (new or updated), against every
    /// inventory row (spec §8 path 2), plus the watchlist (§8c) and the
    /// no-fix re-query on record update (§8).
    public func recordsChanged(ids: [String]) async {
        guard !ids.isEmpty else { return }
        let summaries = db.summaries(ids: ids)
        let affectedByCVE = Dictionary(grouping: db.affected(cveIDs: ids), by: \.cveID).mapValues { $0.map(\.package) }
        let inventory = db.allInventory()
        let terms = db.watchlist()
        let idSet = Set(ids)
        let live = db.findings(status: .open) + db.findings(status: .fixing) + db.findings(status: .mitigated)
        let advisoryFindings = live.filter { $0.vulnID != $0.cveID && $0.cveID.map(idSet.contains) == true }

        var produced: [Finding] = []
        for cve in summaries {
            let rows = affectedByCVE[cve.id] ?? []
            if !terms.isEmpty {
                let hits = Matcher.watchlistMatches(terms: terms, cve: cve, affected: rows)
                if !hits.isEmpty { emit(.watchlistHit(cveID: cve.id, terms: hits)) }
            }
            guard !inventory.isEmpty, !rows.isEmpty else { continue }
            let fast = Matcher.fastPathFindings(cve: cve, affected: rows, inventory: inventory,
                                                fieldReport: db.fieldReport(cveID: cve.id), now: now())
            let kept = Matcher.merge(osv: advisoryFindings.filter { $0.cveID == cve.id }, cna: fast).filter { $0.vulnID == cve.id }
            for f in kept {
                try? db.upsertFinding(f)
                if let stored = db.finding(id: f.id) { produced.append(stored) }
            }
        }

        // A record update may carry the fix a no-fix finding was waiting for.
        let noFix = live.filter { $0.noFix && $0.cveID.map(idSet.contains) == true }
        if !noFix.isEmpty { produced += await requeryOSV(findings: noFix) }

        // Every live finding of a changed record is re-evaluated (an added
        // range, a new severity, a refreshed field report).
        let touched = live.filter { $0.cveID.map(idSet.contains) == true }
        var seen = Set(produced.map(\.id))
        produced += touched.filter { seen.insert($0.id).inserted }
        await afterFindingsChanged(produced)
    }

    // MARK: KEV

    /// One catalogue poll; findings of newly listed CVEs escalate (phone
    /// alarm, auto-fix).
    @discardableResult
    public func kevPass() async -> KEVFeed.PassResult {
        setRunning(.kev, true)
        defer { setRunning(.kev, false) }
        let result = await kevFeed.poll()
        scheduleNext(.kev, in: settings.kev.interval, error: result.error, ok: result.error == nil)
        if !result.added.isEmpty { await kevAdded(ids: result.added) }
        return result
    }

    public func kevAdded(ids: [String]) async {
        let idSet = Set(ids)
        let live = (db.findings(status: .open) + db.findings(status: .fixing)).filter { $0.cveID.map(idSet.contains) == true }
        await afterFindingsChanged(live)
    }

    // MARK: EPSS + NVD

    /// EPSS for every CVE tied to an open finding or the watchlist, and
    /// NVD for the unscored ones (daily).
    public func epssPass() async {
        setRunning(.epss, true)
        defer { setRunning(.epss, false) }
        var ids = Set(liveFindings().compactMap(\.cveID))
        for cve in watchlistRecords() { ids.insert(cve.id) }
        await enrich(cveIDs: Array(ids).sorted(), force: true)
        scheduleNext(.epss, in: settings.epss.interval, ok: db.feedState(.epss)?.lastError == nil)
        emit(.findingsChanged)
    }

    /// EPSS for the given CVEs (once per pass), NVD for the ones with no
    /// CVSS (throttled 12 h per CVE by `NVDClient`).
    func enrich(cveIDs: [String], force: Bool = false) async {
        guard !cveIDs.isEmpty else { return }
        if settings.epss.enabled {
            do {
                try await epss.refresh(cveIDs: cveIDs, into: db)
            } catch {
                var state = db.feedState(.epss) ?? FeedState(source: .epss)
                state.lastError = error.localizedDescription
                try? db.putFeedState(state)
                Log.info("security: EPSS refresh failed: \(error.localizedDescription)")
            }
            emit(.feedStatus(.epss, feedStatus(.epss)))
        }
        if settings.nvdEnabled {
            let unscored = db.summaries(ids: cveIDs).filter { $0.cvssScore == nil }.map(\.id)
            guard !unscored.isEmpty else { return }
            setRunning(.nvd, true)
            defer { setRunning(.nvd, false) }
            let key = nvdAPIKey()
            let client = NVDClient(fetcher: fetcher, apiKey: key, now: now)
            // NVD allows 5 requests / 30 s without a key, 50 with one. Pace
            // under that, cap each pass (the 12 h per-CVE throttle carries the
            // rest to later passes) and stop the pass on the first 429.
            let pace = NVDClient.pace(hasKey: key != nil)
            let cap = NVDClient.lookupsPerPass(hasKey: key != nil)
            var requests = 0
            for id in unscored where db.nvdCheckedAt(cveID: id).map({ now().timeIntervalSince($0) >= NVDClient.recheckInterval }) ?? true {
                guard requests < cap, !Task.isCancelled else { break }
                if requests > 0 { try? await Task.sleep(nanoseconds: UInt64(pace * 1_000_000_000)) }
                requests += 1
                do {
                    _ = try await client.enrich(cveID: id, into: db)
                } catch {
                    var state = db.feedState(.nvd) ?? FeedState(source: .nvd)
                    state.lastError = error.localizedDescription
                    try? db.putFeedState(state)
                    Log.info("security: NVD lookup of \(id) failed: \(error.localizedDescription)")
                    if case NVDClient.ClientError.http(429) = error { break }
                }
            }
        }
    }

    // MARK: Shared lookups

    /// Open and fixing findings everywhere.
    func liveFindings() -> [Finding] {
        db.findings(status: .open) + db.findings(status: .fixing)
    }

    /// Records matching a watchlist term (spec §8c), evaluated over the
    /// store with the matcher's whole-word rule. Query-time, so nothing is
    /// persisted and a removed term disappears at once.
    func watchlistRecords(search: String? = nil, limit: Int = 200) -> [CVESummary] {
        let terms = db.watchlist()
        guard !terms.isEmpty else { return [] }
        var out: [CVESummary] = []
        var seen = Set<String>()
        for term in terms {
            let candidates = db.records(matching: RecordQuery(text: term, limit: limit))
            guard !candidates.isEmpty else { continue }
            let affected = Dictionary(grouping: db.affected(cveIDs: candidates.map(\.id)), by: \.cveID)
            for cve in candidates where seen.insert(cve.id).inserted {
                let rows = (affected[cve.id] ?? []).map(\.package)
                if !Matcher.watchlistMatches(terms: [term], cve: cve, affected: rows).isEmpty { out.append(cve) }
            }
        }
        if let search = search?.trimmingCharacters(in: .whitespaces), !search.isEmpty {
            let needle = search.lowercased()
            out = out.filter { $0.id.lowercased().contains(needle) || $0.title.lowercased().contains(needle) || $0.summary.lowercased().contains(needle) }
        }
        return out.sorted { ($0.updatedAt ?? $0.publishedAt ?? .distantPast) > ($1.updatedAt ?? $1.publishedAt ?? .distantPast) }
    }
}
