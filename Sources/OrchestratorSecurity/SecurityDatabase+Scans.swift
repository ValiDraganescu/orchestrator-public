import Foundation
import SQLite3

// What the last scan of a scope read and what it could not (spec §8
// "Lockfiles scanned", §13 "lockfile parse errors per project"). Both
// tables are replaced whole on every scan of the scope.

/// One source a scan read: a lockfile, a Dockerfile, the Nix profile, an
/// image. `kind` is the format (`LockfileKind.rawValue`, or `nix`,
/// `homebrew`, `docker-image`).
public struct ScannedSource: Hashable, Codable, Sendable, Identifiable {
    public var source: String
    public var kind: String
    public var count: Int
    public var id: String { source }

    public init(source: String, kind: String, count: Int) {
        self.source = source
        self.kind = kind
        self.count = count
    }
}

/// One thing a scan could not read, tied to its source.
public struct ScanProblem: Hashable, Codable, Sendable {
    public var source: String
    public var message: String

    public init(source: String, message: String) {
        self.source = source
        self.message = message
    }
}

extension SecurityDatabase {
    public func replaceScanReport(scope: InventoryScope, sources: [ScannedSource], problems: [ScanProblem], scannedAt: Date = Date()) throws {
        let (pid, path) = Self.scopeColumns(scope)
        try transaction {
            try exec("DELETE FROM scan_sources WHERE project_id = ?1 AND checkout_path = ?2;") { st in
                bindText(st, 1, pid)
                bindText(st, 2, path)
            }
            try exec("DELETE FROM inventory_problems WHERE project_id = ?1 AND checkout_path = ?2;") { st in
                bindText(st, 1, pid)
                bindText(st, 2, path)
            }
            for s in sources {
                try exec("INSERT OR REPLACE INTO scan_sources (project_id, checkout_path, source, kind, item_count, scanned_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6);") { st in
                    bindText(st, 1, pid)
                    bindText(st, 2, path)
                    bindText(st, 3, s.source)
                    bindText(st, 4, s.kind)
                    sqlite3_bind_int(st, 5, Int32(s.count))
                    sqlite3_bind_double(st, 6, scannedAt.timeIntervalSince1970)
                }
            }
            for p in problems {
                try exec("INSERT INTO inventory_problems (project_id, checkout_path, source, message, scanned_at) VALUES (?1, ?2, ?3, ?4, ?5);") { st in
                    bindText(st, 1, pid)
                    bindText(st, 2, path)
                    bindText(st, 3, p.source)
                    bindText(st, 4, p.message)
                    sqlite3_bind_double(st, 5, scannedAt.timeIntervalSince1970)
                }
            }
        }
    }

    public func scannedSources(scope: InventoryScope) -> [ScannedSource] {
        let (pid, path) = Self.scopeColumns(scope)
        return query("SELECT source, kind, item_count FROM scan_sources WHERE project_id = ?1 AND checkout_path = ?2 ORDER BY source;",
                     bind: { st in bindText(st, 1, pid); bindText(st, 2, path) }) { st in
            guard let source = readText(st, 0) else { return nil }
            return ScannedSource(source: source, kind: readText(st, 1) ?? "", count: Int(sqlite3_column_int(st, 2)))
        }
    }

    /// When the scope was last scanned (nil = never).
    public func lastScannedAt(scope: InventoryScope) -> Date? {
        let (pid, path) = Self.scopeColumns(scope)
        return query("SELECT MAX(scanned_at) FROM scan_sources WHERE project_id = ?1 AND checkout_path = ?2;",
                     bind: { st in bindText(st, 1, pid); bindText(st, 2, path) }) { st in readOptDate(st, 0) }.first ?? nil
    }

    public func scanProblems(scope: InventoryScope) -> [ScanProblem] {
        let (pid, path) = Self.scopeColumns(scope)
        return query("SELECT source, message FROM inventory_problems WHERE project_id = ?1 AND checkout_path = ?2 ORDER BY rowid;",
                     bind: { st in bindText(st, 1, pid); bindText(st, 2, path) }, read: readScanProblem)
    }

    /// Every scope's problems (the Doctor check).
    public func allScanProblems() -> [InventoryScope: [ScanProblem]] {
        var out: [InventoryScope: [ScanProblem]] = [:]
        let rows: [(InventoryScope, ScanProblem)] = query("SELECT project_id, checkout_path, source, message FROM inventory_problems ORDER BY rowid;", bind: { _ in }) { st in
            guard let scope = Self.scope(projectID: readText(st, 0) ?? "", checkoutPath: readText(st, 1) ?? ""),
                  let source = readText(st, 2), let message = readText(st, 3) else { return nil }
            return (scope, ScanProblem(source: source, message: message))
        }
        for (scope, problem) in rows { out[scope, default: []].append(problem) }
        return out
    }

    private func readScanProblem(_ st: OpaquePointer) -> ScanProblem? {
        guard let source = readText(st, 0), let message = readText(st, 1) else { return nil }
        return ScanProblem(source: source, message: message)
    }
}

extension SecurityDatabase {
    /// Every stored scan problem in the Doctor's shape (`security.lockfiles`
    /// check). `projectNames` resolves a project id to its display name;
    /// unknown ids show their uuid, This Mac is "This Mac".
    public func lockfileProblems(projectNames: [UUID: String]) -> [LockfileProblem] {
        var out: [LockfileProblem] = []
        for (scope, problems) in allScanProblems().sorted(by: { Self.scopeColumns($0.key) < Self.scopeColumns($1.key) }) {
            let project: String
            switch scope {
            case .thisMac: project = "This Mac"
            case .checkout(let id, let path):
                let name = projectNames[id] ?? id.uuidString
                project = (path as NSString).lastPathComponent.isEmpty ? name : "\(name) (\((path as NSString).lastPathComponent))"
            }
            for p in problems { out.append(LockfileProblem(project: project, file: p.source, message: p.message)) }
        }
        return out
    }
}
