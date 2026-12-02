import Foundation

/// Copies a sqlite database (and its `-wal` / `-shm` siblings) next to
/// itself before a schema migration or a from-future refusal. Backups are
/// the recovery path and are never deleted programmatically.
public enum SQLiteBackup {
    /// Returns the main file's backup path, nil when there was nothing to copy.
    @discardableResult
    public static func backup(databaseURL: URL, reason: String) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: databaseURL.path) else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate, .withTime]
        let stamp = f.string(from: Date()).replacingOccurrences(of: ":", with: "")
        let safe = reason.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "-", options: .regularExpression)
        var main: String?
        for suffix in ["", "-wal", "-shm"] {
            let src = URL(fileURLWithPath: databaseURL.path + suffix)
            guard fm.fileExists(atPath: src.path) else { continue }
            let dst = databaseURL.deletingLastPathComponent()
                .appendingPathComponent("\(databaseURL.lastPathComponent)\(suffix).backup-\(stamp)-\(safe)")
            if (try? fm.copyItem(at: src, to: dst)) != nil, suffix.isEmpty { main = dst.path }
        }
        return main
    }
}
