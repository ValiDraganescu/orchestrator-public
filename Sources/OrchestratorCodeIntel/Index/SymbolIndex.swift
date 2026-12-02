import Foundation
import OrchestratorCore
import OrchestratorSyntax

/// One file's declarations, as the index stores them.
struct FileRecord: Codable, Sendable {
    var modified: Double
    var size: Int
    var language: String
    var symbols: [ExtractedSymbol]
}

/// A declared name, for completion: its commonest kind, how many
/// declarations share it, and the first file that declares it.
public struct IndexedName: Sendable {
    public let name: String
    public let kind: String
    public let isMember: Bool
    public let count: Int
    public let path: String
    public let line: Int
}

/// The index's names per language family (JS / TS / TSX share one), split
/// by lower-cased first letter, and the member names (methods,
/// properties) for completing after a dot.
struct NameTable: Sendable {
    struct Family: Sendable {
        var buckets: [UInt8: [IndexedName]] = [:]
        var members: [IndexedName] = []
    }

    var families: [String: Family] = [:]

    static func familyKey(_ language: SyntaxLanguage) -> String {
        switch language {
        case .javascript, .typescript, .tsx: return "js"
        default: return language.rawValue
        }
    }

    static func build(_ records: [String: FileRecord]) -> NameTable {
        struct Accumulator { var kinds: [String: Int] = [:]; var member = false; var count = 0; var path = ""; var line = 0 }
        var byFamily: [String: [String: Accumulator]] = [:]
        for (path, record) in records {
            guard let language = SyntaxLanguage(rawValue: record.language) else { continue }
            let key = familyKey(language)
            for symbol in record.symbols {
                var entry = byFamily[key]?[symbol.name] ?? Accumulator()
                if entry.count == 0 || path < entry.path { entry.path = path; entry.line = symbol.line }
                entry.count += 1
                entry.kinds[symbol.kind, default: 0] += 1
                if symbol.isMember { entry.member = true }
                byFamily[key, default: [:]][symbol.name] = entry
            }
        }
        var table = NameTable()
        for (key, names) in byFamily {
            var family = Family()
            for (name, entry) in names {
                guard let first = name.utf8.first else { continue }
                let kind = entry.kinds.max { $0.value < $1.value }?.key ?? "symbol"
                let item = IndexedName(name: name, kind: kind, isMember: entry.member, count: entry.count, path: entry.path, line: entry.line)
                family.buckets[first | 0x20, default: []].append(item)
                if entry.member { family.members.append(item) }
            }
            table.families[key] = family
        }
        return table
    }
}

/// A worktree's own index of what its files declare, built with tree-sitter
/// (the `navigation.scm` queries ⌘-click uses), kept in memory, cached on
/// disk per worktree (`code-intel/indexes/`) so a relaunch re-reads only
/// what changed, and kept current by an FSEvents watcher. It answers
/// completion in any language right away, and stands in while a language
/// server starts or where there is none.
@MainActor
public final class SymbolIndex: ObservableObject {
    public enum Phase: Equatable, Sendable {
        case idle
        case listing
        case indexing(done: Int, total: Int)
        case ready
        case failed(String)
    }

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var fileCount = 0
    @Published public private(set) var symbolCount = 0
    @Published public private(set) var lastIndexed: Date?
    /// Seconds the last full pass took (reading the cache included).
    @Published public private(set) var lastDuration: Double?

    public let root: String
    private var records: [String: FileRecord] = [:]
    private(set) var table = NameTable()
    private var watcher: FileEventStream?
    private var buildTask: Task<Void, Never>?
    private var pending: [String: FileEventStream.Change.Kind] = [:]
    private var updateTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var lastFullPass: Date?

    /// Source files changed on disk (the workspace tells its servers).
    var onFilesChanged: (([FileEventStream.Change]) -> Void)?

    nonisolated static let maxFileBytes = 1_000_000
    nonisolated static let cacheVersion = 1

    init(root: String) {
        self.root = root
    }

    var cachePath: String { CodeIntelPaths.indexes + "/" + CodeIntelPaths.key(for: root) + ".plist" }

    /// Builds it the first time and starts watching; afterwards re-checks
    /// the disk at most every 5 minutes (a branch switch the watcher saw is
    /// already in).
    func start() {
        if watcher == nil {
            watcher = FileEventStream(path: root) { [weak self] changes, rescan in
                self?.filesChanged(changes, rescan: rescan)
            }
        }
        switch phase {
        case .listing, .indexing: return
        case .ready where (lastFullPass?.timeIntervalSinceNow ?? -1000) > -300: return
        default: fullPass()
        }
    }

    func stop() {
        watcher = nil
        buildTask?.cancel()
        updateTask?.cancel()
    }

    /// Forgets everything and reads every file again.
    public func reindex() {
        buildTask?.cancel()
        records.removeAll()
        try? FileManager.default.removeItem(atPath: cachePath)
        phase = .idle
        fullPass(useCache: false)
    }

    // MARK: Full pass

    private func fullPass(useCache: Bool = true) {
        buildTask?.cancel()
        phase = .listing
        let root = self.root
        let cachePath = self.cachePath
        let known = records
        let started = Date()
        buildTask = Task { [weak self] in
            let progress: @Sendable (Int, Int) -> Void = { done, total in
                Task { @MainActor in
                    guard let self, case .indexing = self.phase else { return }
                    self.phase = .indexing(done: done, total: total)
                }
            }
            let begin: @Sendable (Int) -> Void = { total in
                Task { @MainActor in self?.phase = .indexing(done: 0, total: total) }
            }
            let result = await Task.detached(priority: .utility) {
                await Self.scan(root: root, known: known, cachePath: useCache ? cachePath : nil, begin: begin, progress: progress)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.records = result.records
            self.table = result.table
            self.fileCount = result.records.count
            self.symbolCount = result.symbolCount
            self.lastIndexed = Date()
            self.lastFullPass = Date()
            self.lastDuration = Date().timeIntervalSince(started)
            self.phase = .ready
            self.scheduleSave(after: 0)
        }
    }

    private struct ScanResult: Sendable {
        var records: [String: FileRecord]
        var table: NameTable
        var symbolCount: Int
    }

    private nonisolated static func scan(root: String, known: [String: FileRecord], cachePath: String?,
                                         begin: @Sendable (Int) -> Void,
                                         progress: @escaping @Sendable (Int, Int) -> Void) async -> ScanResult {
        var records = known
        if records.isEmpty, let cachePath { records = loadCache(cachePath) }
        let listing = FileIndex.load(root: root, includeIgnored: false)
        var current: [String: FileRecord] = [:]
        var toRead: [(path: String, language: SyntaxLanguage, modified: Double, size: Int)] = []
        let fm = FileManager.default
        for path in listing.paths {
            guard let language = indexedLanguage(path) else { continue }
            guard let attributes = try? fm.attributesOfItem(atPath: root + "/" + path),
                  let size = (attributes[.size] as? NSNumber)?.intValue, size <= SymbolIndex.maxFileBytes,
                  let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 else { continue }
            if let record = records[path], record.modified == modified, record.size == size {
                current[path] = record
            } else {
                toRead.append((path, language, modified, size))
            }
        }
        begin(toRead.count)
        let workers = max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
        var done = 0
        var lastReport = Date.distantPast
        await withTaskGroup(of: (String, FileRecord?).self) { group in
            var next = 0
            func add() {
                guard next < toRead.count else { return }
                let item = toRead[next]
                next += 1
                group.addTask(priority: .utility) {
                    (item.path, readRecord(root: root, path: item.path, language: item.language, modified: item.modified, size: item.size))
                }
            }
            for _ in 0..<workers { add() }
            while let (path, record) = await group.next() {
                if Task.isCancelled { group.cancelAll(); break }
                if let record { current[path] = record }
                done += 1
                if Date().timeIntervalSince(lastReport) > 0.15 || done == toRead.count {
                    lastReport = Date()
                    progress(done, toRead.count)
                }
                add()
            }
        }
        let table = NameTable.build(current)
        return ScanResult(records: current, table: table, symbolCount: current.values.reduce(0) { $0 + $1.symbols.count })
    }

    nonisolated static func indexedLanguage(_ path: String) -> SyntaxLanguage? {
        let name = (path as NSString).lastPathComponent
        if name.hasSuffix(".min.js") || name.hasSuffix(".d.ts.map") { return nil }
        guard let language = SyntaxLanguage.detect(path: path), supported(language) else { return nil }
        return language
    }

    private nonisolated static let supportLock = NSLock()
    nonisolated(unsafe) private static var supportCache: [SyntaxLanguage: Bool] = [:]

    private nonisolated static func supported(_ language: SyntaxLanguage) -> Bool {
        supportLock.lock()
        defer { supportLock.unlock() }
        if let known = supportCache[language] { return known }
        let value = SymbolExtractor.supports(language)
        supportCache[language] = value
        return value
    }

    nonisolated static func readRecord(root: String, path: String, language: SyntaxLanguage, modified: Double, size: Int) -> FileRecord? {
        guard let data = FileManager.default.contents(atPath: root + "/" + path),
              let text = String(data: data, encoding: .utf8),
              let symbols = SymbolExtractor.symbols(in: text, language: language) else { return nil }
        return FileRecord(modified: modified, size: size, language: language.rawValue, symbols: symbols)
    }

    // MARK: Watching

    private func filesChanged(_ changes: [FileEventStream.Change], rescan: Bool) {
        if rescan {
            lastFullPass = nil
            if phase == .ready { fullPass() }
            return
        }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        var relevant: [FileEventStream.Change] = []
        for change in changes where change.path.hasPrefix(prefix) {
            let relative = String(change.path.dropFirst(prefix.count))
            if Self.isSkipped(relative) { continue }
            relevant.append(change)
            if Self.indexedLanguage(relative) != nil { pending[relative] = change.kind }
        }
        if !relevant.isEmpty { onFilesChanged?(relevant) }
        guard !pending.isEmpty, phase == .ready else { return }
        updateTask?.cancel()
        updateTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.applyPending()
        }
    }

    nonisolated static func isSkipped(_ relative: String) -> Bool {
        for part in relative.split(separator: "/").dropLast() {
            if part == ".git" || part == "node_modules" || part == ".build" || part == "DerivedData"
                || part == "dist" || part == "target" || part == "Pods" || part == ".next" { return true }
        }
        return false
    }

    private func applyPending() async {
        let batch = pending
        pending.removeAll()
        let root = self.root
        let updates = await Task.detached(priority: .utility) { () -> [String: FileRecord?] in
            var out: [String: FileRecord?] = [:]
            for (path, kind) in batch {
                guard kind != .deleted, let language = SymbolIndex.indexedLanguage(path),
                      let attributes = try? FileManager.default.attributesOfItem(atPath: root + "/" + path),
                      let size = (attributes[.size] as? NSNumber)?.intValue, size <= SymbolIndex.maxFileBytes,
                      let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 else {
                    out[path] = .some(nil)
                    continue
                }
                out[path] = SymbolIndex.readRecord(root: root, path: path, language: language, modified: modified, size: size)
            }
            return out
        }.value
        for (path, record) in updates { records[path] = record }
        let snapshot = records
        let table = await Task.detached(priority: .utility) { NameTable.build(snapshot) }.value
        self.table = table
        fileCount = records.count
        symbolCount = records.values.reduce(0) { $0 + $1.symbols.count }
        lastIndexed = Date()
        scheduleSave(after: 10)
    }

    // MARK: Cache

    private struct Cache: Codable {
        var version: Int
        var records: [String: FileRecord]
    }

    private func scheduleSave(after seconds: Double) {
        saveTask?.cancel()
        let snapshot = records
        let path = cachePath
        saveTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await Task.detached(priority: .background) {
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                guard let data = try? encoder.encode(Cache(version: SymbolIndex.cacheVersion, records: snapshot)) else { return }
                try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
            }.value
        }
    }

    private nonisolated static func loadCache(_ path: String) -> [String: FileRecord] {
        guard let data = FileManager.default.contents(atPath: path),
              let cache = try? PropertyListDecoder().decode(Cache.self, from: data),
              cache.version == cacheVersion else { return [:] }
        return cache.records
    }

    // MARK: Queries

    /// Names starting with the same letter as `prefix` (any case), or the
    /// member names when `members`, commonest first.
    func names(for language: SyntaxLanguage, prefix: String, members: Bool, limit: Int = 4000) -> [IndexedName] {
        guard let family = table.families[NameTable.familyKey(language)] else { return [] }
        let list: [IndexedName]
        if members {
            list = family.members
        } else if let first = prefix.utf8.first {
            list = family.buckets[first | 0x20] ?? []
        } else {
            return []
        }
        if list.count <= limit { return list }
        return Array(list.sorted { $0.count > $1.count }.prefix(limit))
    }
}
