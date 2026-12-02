import Foundation
import SQLite3

// `package_releases`: the newest stable release of each tracked package,
// shared by every project (the outdated-dependency check, `Outdated/`).

extension SecurityDatabase {
    /// Store one registry answer. A failed read (`latest == nil`) keeps the
    /// last known release and only records the error and when it was tried,
    /// so a registry hiccup never makes a package read as up to date.
    public func putRelease(_ r: LatestRelease) throws {
        try transaction {
            try exec("""
                INSERT INTO package_releases (ecosystem, name, latest, published_at, moved_to, checked_at, error)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
                ON CONFLICT(ecosystem, name) DO UPDATE SET
                    latest = COALESCE(excluded.latest, package_releases.latest),
                    published_at = CASE WHEN excluded.latest IS NULL THEN package_releases.published_at ELSE excluded.published_at END,
                    moved_to = CASE WHEN excluded.latest IS NULL THEN package_releases.moved_to ELSE excluded.moved_to END,
                    checked_at = excluded.checked_at, error = excluded.error;
                """) { st in
                bindText(st, 1, r.ecosystem.rawValue)
                bindText(st, 2, r.name)
                bindOptText(st, 3, r.latest)
                bindOptDate(st, 4, r.publishedAt)
                bindOptText(st, 5, r.movedTo)
                sqlite3_bind_double(st, 6, r.checkedAt.timeIntervalSince1970)
                bindOptText(st, 7, r.error)
            }
        }
    }

    public func release(_ key: PackageKey) -> LatestRelease? {
        query("SELECT ecosystem, name, latest, published_at, moved_to, checked_at, error FROM package_releases WHERE ecosystem = ?1 AND name = ?2;",
              bind: { st in bindText(st, 1, key.ecosystem.rawValue); bindText(st, 2, key.name) }, read: readRelease).first
    }

    /// The stored answers for `keys` (missing ones are absent).
    public func releases(_ keys: Set<PackageKey>) -> [PackageKey: LatestRelease] {
        guard !keys.isEmpty else { return [:] }
        var out: [PackageKey: LatestRelease] = [:]
        // Few ecosystems, so one query per ecosystem and a filter in memory.
        for eco in Set(keys.map(\.ecosystem)) {
            let rows = query("SELECT ecosystem, name, latest, published_at, moved_to, checked_at, error FROM package_releases WHERE ecosystem = ?1;",
                             bind: { st in bindText(st, 1, eco.rawValue) }, read: readRelease)
            for r in rows {
                let key = PackageKey(ecosystem: r.ecosystem, name: r.name)
                if keys.contains(key) { out[key] = r }
            }
        }
        return out
    }

    private func readRelease(_ st: OpaquePointer) -> LatestRelease? {
        guard let eco = readText(st, 0), let name = readText(st, 1), let checked = readOptDate(st, 5) else { return nil }
        return LatestRelease(ecosystem: Ecosystem(eco), name: name, latest: readText(st, 2), publishedAt: readOptDate(st, 3),
                             movedTo: readText(st, 4), checkedAt: checked, error: readText(st, 6))
    }
}

extension SecurityDatabase {
    /// The outdated dependencies of one scope (a project's main report):
    /// its inventory joined with the stored releases and its open findings.
    public func outdatedReport(scope: InventoryScope) -> OutdatedReport {
        let items = self.inventory(scope: scope)
        let keys = Set(items.filter(Outdated.isTracked).map { PackageKey(ecosystem: $0.ecosystem, name: $0.name) })
        let open = findings(scope: scope).filter { $0.status == .open || $0.status == .fixing }
        return Outdated.report(inventory: items, releases: releases(keys), openFindings: open)
    }

    /// The packages of a scope the registry pass tracks.
    public func trackedPackages(scope: InventoryScope) -> Set<PackageKey> {
        Set(inventory(scope: scope).filter(Outdated.isTracked).map { PackageKey(ecosystem: $0.ecosystem, name: $0.name) })
    }
}
