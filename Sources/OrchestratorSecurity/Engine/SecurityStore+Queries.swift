import Foundation

// The store's read side: the feed views, one CVE's detail, a scope's
// findings, inventory and lockfiles. Each reads the database off main and
// returns values; views key their reloads on `changeCount`.

extension SecurityStore {
    /// The feed list for one sidebar view, newest first, with an optional
    /// text search over id, title, summary and package names.
    public func feed(view: SecurityFeedView, search: String = "", limit: Int = 300) async -> [SecurityFeedRow] {
        let db = database
        let engine = self.engine
        let now = Date()
        let watchlist: [CVESummary] = view == .watchlist ? await engine.watchlistRecords(search: search, limit: limit) : []
        return await Self.offMain {
            let text = search.trimmingCharacters(in: .whitespaces)
            var records: [CVESummary]
            switch view {
            case .affectingProjects:
                let ids = Set((db.findings(status: .open) + db.findings(status: .fixing) + db.findings(status: .mitigated))
                    .filter { $0.scope.projectID != nil }.compactMap(\.cveID))
                records = Self.filter(db.summaries(ids: Array(ids)), text: text)
            case .kev:
                records = db.records(matching: RecordQuery(kevOnly: true, text: text.isEmpty ? nil : text, limit: limit))
            case .watchlist:
                records = watchlist
            case .recent24h:
                records = db.records(matching: RecordQuery(since: now.addingTimeInterval(-24 * 3600), text: text.isEmpty ? nil : text, limit: limit))
            case .ignored:
                let ids = Set(db.findings(status: .ignored).compactMap(\.cveID))
                records = Self.filter(db.summaries(ids: Array(ids)), text: text)
            }
            records.sort { ($0.updatedAt ?? $0.publishedAt ?? $0.seenAt ?? .distantPast) > ($1.updatedAt ?? $1.publishedAt ?? $1.seenAt ?? .distantPast) }
            if records.count > limit { records = Array(records.prefix(limit)) }
            let live = db.findings(status: .open) + db.findings(status: .fixing) + db.findings(status: .mitigated)
                + (view == .ignored ? db.findings(status: .ignored) : [])
            let byCVE = Dictionary(grouping: live.filter { $0.cveID != nil }, by: { $0.cveID! })
            return records.map { cve in
                let fs = byCVE[cve.id] ?? []
                var projectIDs: [UUID] = []
                var packages: [String] = []
                for f in fs {
                    if let pid = f.scope.projectID, !projectIDs.contains(pid) { projectIDs.append(pid) }
                    let label = f.fixed.map { "\(f.package) \(f.installed) → \($0)" } ?? "\(f.package) \(f.installed)"
                    if !packages.contains(label) { packages.append(label) }
                }
                return SecurityFeedRow(cve: cve, projectIDs: projectIDs, packages: packages, hitsThisMac: fs.contains { $0.scope == .thisMac })
            }
        }
    }

    nonisolated static func filter(_ records: [CVESummary], text: String) -> [CVESummary] {
        guard !text.isEmpty else { return records }
        let needle = text.lowercased()
        return records.filter { $0.id.lowercased().contains(needle) || $0.title.lowercased().contains(needle) || $0.summary.lowercased().contains(needle) }
    }

    /// Everything the detail pane shows for one CVE; nil when the store
    /// doesn't have it.
    public func cveDetail(id: String) async -> SecurityCVEDetail? {
        let db = database
        return await Self.offMain {
            guard let summary = db.summary(id: id) else { return nil }
            let affected = db.affected(cveIDs: [id]).map(\.package)
            let findings = db.findings(status: nil).filter { $0.cveID == id || $0.vulnID == id }
            let report = db.fieldReport(cveID: id)
            let nvdCheckedAt = db.nvdCheckedAt(cveID: id)
            var timeline: [SecurityCVEDetail.TimelineEntry] = []
            if let d = summary.publishedAt { timeline.append(.init(kind: .published, date: d, note: summary.assigner)) }
            if let d = summary.seenAt { timeline.append(.init(kind: .seen, date: d)) }
            if let d = summary.updatedAt, d != summary.publishedAt { timeline.append(.init(kind: .updated, date: d)) }
            if let d = summary.updatedAt ?? summary.publishedAt, summary.ssvcExploitation != nil || summary.ssvcAutomatable != nil {
                let note = [summary.ssvcExploitation.map { "exploitation \($0)" }, summary.ssvcAutomatable.map { "automatable \($0)" }].compactMap { $0 }.joined(separator: ", ")
                timeline.append(.init(kind: .adp, date: d, note: note))
            }
            if let d = summary.kevAddedAt {
                timeline.append(.init(kind: .kev, date: d, note: summary.kevDueAt.map { "due \(Self.day($0))" }))
            }
            if let report { timeline.append(.init(kind: .fieldReport, date: report.createdAt, note: report.costUSD.map { String(format: "$%.2f", $0) })) }
            if let d = nvdCheckedAt { timeline.append(.init(kind: .nvdChecked, date: d, note: summary.cvssScore.map { "CVSS \($0)" } ?? "no score")) }
            timeline.sort { $0.date < $1.date }
            return SecurityCVEDetail(summary: summary, affected: affected, findings: findings, fieldReport: report, timeline: timeline, nvdCheckedAt: nvdCheckedAt)
        }
    }

    /// A project's findings in one checkout (all when `checkout` is nil),
    /// open and fixing first, then ignored, then fixed; newest first within.
    public func findings(projectID: UUID, checkout: String?, includeClosed: Bool = true) async -> [Finding] {
        let db = database
        return await Self.offMain {
            let all = checkout.map { db.findings(scope: .checkout(projectID: projectID, checkoutPath: $0)) } ?? db.findings(projectID: projectID)
            return Self.ordered(all, includeClosed: includeClosed)
        }
    }

    public func findings(scope: InventoryScope, includeClosed: Bool = true) async -> [Finding] {
        let db = database
        return await Self.offMain { Self.ordered(db.findings(scope: scope), includeClosed: includeClosed) }
    }

    nonisolated static func ordered(_ findings: [Finding], includeClosed: Bool) -> [Finding] {
        let rank: (FindingStatus) -> Int = { s in
            switch s {
            case .open: return 0
            case .fixing: return 1
            case .mitigated: return 2
            case .ignored: return 3
            case .fixed: return 4
            }
        }
        return findings.filter { includeClosed || $0.status != .fixed }
            .sorted { a, b in
                let ra = rank(a.status), rb = rank(b.status)
                if ra != rb { return ra < rb }
                return a.firstSeenAt > b.firstSeenAt
            }
    }

    /// The Dependencies view: every row of a scope.
    public func inventory(scope: InventoryScope) async -> [InventoryItem] {
        let db = database
        return await Self.offMain { db.inventory(scope: scope) }
    }

    /// The sources the last scan read in a scope (`scan_sources`), with
    /// their kind and row count; derived from the rows for a scope scanned
    /// before the report table existed.
    public func lockfiles(scope: InventoryScope) async -> [SecurityLockfile] {
        let db = database
        return await Self.offMain {
            let reported = db.scannedSources(scope: scope)
            if !reported.isEmpty {
                return reported.map { SecurityLockfile(source: $0.source, ecosystem: Ecosystem($0.kind), count: $0.count) }
            }
            var counts: [String: Int] = [:]
            var order: [String] = []
            for item in db.inventory(scope: scope) {
                let key = "\(item.source)\u{0}\(item.ecosystem.rawValue)"
                if counts[key] == nil { order.append(key) }
                counts[key, default: 0] += 1
            }
            return order.map { key in
                let parts = key.split(separator: "\u{0}", maxSplits: 1).map(String.init)
                return SecurityLockfile(source: parts[0], ecosystem: Ecosystem(parts.count > 1 ? parts[1] : ""), count: counts[key] ?? 0)
            }
        }
    }

    /// When the scope was last scanned (nil = never), and its problems.
    public func scanReport(scope: InventoryScope) async -> (scannedAt: Date?, problems: [ScanProblem]) {
        let db = database
        return await Self.offMain { (db.lastScannedAt(scope: scope), db.scanProblems(scope: scope)) }
    }

    public func watchlist() async -> [String] {
        let db = database
        return await Self.offMain { db.watchlist() }
    }

    public func fieldReport(cveID: String) async -> FieldReport? {
        let db = database
        return await Self.offMain { db.fieldReport(cveID: cveID) }
    }

    public func fieldReportBudget() async -> FieldReports.Budget {
        await engine.fieldReportBudget()
    }

    nonisolated private static func day(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
