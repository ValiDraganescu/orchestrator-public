import Foundation
import OrchestratorShared

/// One generated worktree icon in the cache.
public struct WorktreeIcon: Codable, Equatable, Sendable {
    public var id: String
    /// What the icon depicts and which concepts it fits: the text Claude
    /// reads when deciding whether a new worktree can reuse it.
    public var description: String
    public var keywords: [String]
    public var createdAt: Date
    /// Last time a worktree showing this icon was on screen. Unused for
    /// `WorktreeIconLibrary.expiry` → the icon is deleted.
    public var lastUsedAt: Date
    /// Worktree names it was generated for or reused by, first is the
    /// original.
    public var names: [String]
    /// Times Claude picked it for another worktree instead of drawing.
    public var reuseCount: Int
}

/// The worktree icon cache on disk:
/// `<App Support>/worktree-icons/index.json` (icons + which worktree shows
/// which), `icons/<id>.svg`, and `usage.jsonl`, an append-only log of every
/// decision (generated / reused / failed / expired) — the data for judging
/// whether the cache is worth keeping.
///
/// Not thread-safe: `WorktreeIconService` owns the one instance on the
/// main actor; the files are small.
public final class WorktreeIconLibrary {
    public static let expiry: TimeInterval = 30 * 24 * 3600

    struct Index: Codable {
        var icons: [WorktreeIcon] = []
        /// Normalized worktree path → icon id.
        var assignments: [String: String] = [:]
    }

    public let directory: String
    private(set) var index = Index()

    public init(directory: String = WorktreeIconLibrary.defaultDirectory()) {
        self.directory = directory
        if let data = FileManager.default.contents(atPath: indexPath),
           let decoded = try? JSONDecoder.iso.decode(Index.self, from: data) {
            index = decoded
        }
    }

    /// `~/Library/Application Support/<AppName>/worktree-icons/`.
    public static func defaultDirectory() -> String {
        let fm = FileManager.default
        let base = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? fm.homeDirectoryForCurrentUser
        return base
            .appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("worktree-icons", isDirectory: true)
            .path
    }

    var indexPath: String { (directory as NSString).appendingPathComponent("index.json") }
    public var logPath: String { (directory as NSString).appendingPathComponent("usage.jsonl") }
    public func svgPath(for id: String) -> String {
        (directory as NSString).appendingPathComponent("icons/\(id).svg")
    }

    public var icons: [WorktreeIcon] { index.icons }

    public func icon(id: String) -> WorktreeIcon? { index.icons.first { $0.id == id } }

    /// The icon a worktree already shows, if it (and its file) still exist.
    public func assignedIcon(forPath path: String) -> WorktreeIcon? {
        guard let id = index.assignments[path], let icon = icon(id: id),
              FileManager.default.fileExists(atPath: svgPath(for: id)) else { return nil }
        return icon
    }

    // MARK: - Mutations (each saves)

    /// Store a newly drawn icon and give it to the worktree at `path`.
    @discardableResult
    public func add(svg: String, description: String, keywords: [String], name: String,
                    path: String, now: Date = Date()) throws -> WorktreeIcon {
        let icon = WorktreeIcon(id: UUID().uuidString.lowercased(), description: description, keywords: keywords,
                                createdAt: now, lastUsedAt: now, names: [name], reuseCount: 0)
        let file = svgPath(for: icon.id)
        try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try Data(svg.utf8).write(to: URL(fileURLWithPath: file), options: .atomic)
        index.icons.append(icon)
        index.assignments[path] = icon.id
        save()
        return icon
    }

    /// Give an existing icon to the worktree at `path`.
    public func reuse(_ id: String, name: String, path: String, now: Date = Date()) {
        guard let i = index.icons.firstIndex(where: { $0.id == id }) else { return }
        index.icons[i].reuseCount += 1
        index.icons[i].lastUsedAt = now
        if !index.icons[i].names.contains(name) { index.icons[i].names.append(name) }
        index.assignments[path] = id
        save()
    }

    /// Mark an icon as seen. Saves at most once an hour per icon: the
    /// expiry is counted in days.
    public func touch(_ id: String, now: Date = Date()) {
        guard let i = index.icons.firstIndex(where: { $0.id == id }),
              now.timeIntervalSince(index.icons[i].lastUsedAt) > 3600 else { return }
        index.icons[i].lastUsedAt = now
        save()
    }

    /// Delete icons unused for `expiry` (file, entry and the assignments
    /// pointing at them). Returns the expired icons.
    @discardableResult
    public func pruneExpired(now: Date = Date()) -> [WorktreeIcon] {
        let expired = index.icons.filter { now.timeIntervalSince($0.lastUsedAt) > Self.expiry }
        guard !expired.isEmpty else { return [] }
        let ids = Set(expired.map(\.id))
        for id in ids { try? FileManager.default.removeItem(atPath: svgPath(for: id)) }
        index.icons.removeAll { ids.contains($0.id) }
        index.assignments = index.assignments.filter { !ids.contains($0.value) }
        save()
        for icon in expired {
            log(.init(event: .expired, worktree: icon.names.first ?? "", iconID: icon.id,
                      detail: "unused since \(ISO8601DateFormatter().string(from: icon.lastUsedAt)), reused \(icon.reuseCount)×"),
                now: now)
        }
        return expired
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try JSONEncoder.iso.encode(index).write(to: URL(fileURLWithPath: indexPath), options: .atomic)
        } catch {
            Log.info("WorktreeIcons: cannot save index: \(error)")
        }
    }

    // MARK: - Usage log

    public struct LogEntry: Codable, Equatable {
        public enum Event: String, Codable { case generated, reused, failed, expired }
        public var ts: Date = Date()
        public var event: Event
        public var worktree: String
        public var branch: String?
        public var iconID: String?
        /// Icons Claude could pick from when it decided.
        public var catalogSize: Int?
        public var durationMs: Int?
        public var detail: String?

        public init(event: Event, worktree: String, branch: String? = nil, iconID: String? = nil,
                    catalogSize: Int? = nil, durationMs: Int? = nil, detail: String? = nil) {
            self.event = event
            self.worktree = worktree
            self.branch = branch
            self.iconID = iconID
            self.catalogSize = catalogSize
            self.durationMs = durationMs
            self.detail = detail
        }
    }

    public func log(_ entry: LogEntry, now: Date = Date()) {
        var entry = entry
        entry.ts = now
        guard var line = try? JSONEncoder.iso.encode(entry) else { return }
        line.append(0x0A)
        let fm = FileManager.default
        try? fm.createDirectory(atPath: directory, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: logPath) { fm.createFile(atPath: logPath, contents: nil) }
        guard let handle = FileHandle(forWritingAtPath: logPath) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }

    /// Every logged decision, oldest first.
    public func logEntries() -> [LogEntry] {
        guard let data = FileManager.default.contents(atPath: logPath) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? JSONDecoder.iso.decode(LogEntry.self, from: Data($0)) }
    }
}

private extension JSONEncoder {
    static let iso: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
}

private extension JSONDecoder {
    static let iso: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
