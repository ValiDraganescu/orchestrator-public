import Foundation
import OrchestratorCore

/// A checkout's file list made ready for name lookups: git's view of it (`FileIndex`, no
/// git-ignored files) minus `Vendor/`, `node_modules/` and `.build/` at any depth, with the
/// files by name and by name without extension. Built once per load, kept by `HomeworkFileCache`.
public struct HomeworkFiles: Sendable {
    /// The checkout as the caller named it, and its real path (`realpath`).
    public let root: String
    let realRoot: String
    let paths: Set<String>
    /// `CommentDelivery.swift` → its paths.
    let byName: [String: [String]]
    /// `CommentDelivery` → its paths.
    let byBase: [String: [String]]

    static let skippedFolders: Set<Substring> = ["Vendor", "node_modules", ".build"]

    public init(index: FileIndex) {
        root = index.root.count > 1 && index.root.hasSuffix("/") ? String(index.root.dropLast()) : index.root
        realRoot = KnowledgeUsageClassifier.Resolver.realPath(root)
        var paths = Set<String>(), byName: [String: [String]] = [:], byBase: [String: [String]] = [:]
        for path in index.paths {
            let parts = path.split(separator: "/")
            guard let name = parts.last, !parts.dropLast().contains(where: Self.skippedFolders.contains) else { continue }
            paths.insert(path)
            byName[String(name), default: []].append(path)
            if let dot = name.lastIndex(of: "."), dot != name.startIndex {
                byBase[String(name[..<dot]), default: []].append(path)
            }
        }
        self.paths = paths
        self.byName = byName
        self.byBase = byBase
    }

    public var count: Int { paths.count }

    func contains(_ path: String) -> Bool { paths.contains(path) }

    /// The path relative to the checkout when `absolute` is under it (as named or as its real
    /// path, `/var` and `/private/var` alike). No file system call: the text's path is only compared.
    func relative(_ absolute: String) -> String? {
        for base in Self.spellings(of: root) + Self.spellings(of: realRoot) {
            if absolute.hasPrefix(base + "/") { return String(absolute.dropFirst(base.count + 1)) }
        }
        return nil
    }

    private static func spellings(of path: String) -> [String] {
        if path.hasPrefix("/private/") { return [path, String(path.dropFirst("/private".count))] }
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") { return [path, "/private" + path] }
        return [path]
    }
}

/// The checkout's `HomeworkFiles`, loaded when first asked and again when the copy is older
/// than `maxAge` at the time it is asked (D14): never per tool call, never on main.
public final class HomeworkFileCache: @unchecked Sendable {
    public static let maxAge: TimeInterval = 60

    private let lock = NSLock()
    private var entries: [String: (files: HomeworkFiles, loaded: Date)] = [:]

    public init() {}

    /// The file list of the checkout at `root`. A reload runs git on a global queue.
    public func files(for root: String) async -> HomeworkFiles {
        let asked = Date()
        if let cached = lock.withLock({ entries[root] }), asked.timeIntervalSince(cached.loaded) < Self.maxAge {
            return cached.files
        }
        let files = await withCheckedContinuation { (done: CheckedContinuation<HomeworkFiles, Never>) in
            DispatchQueue.global(qos: .utility).async { done.resume(returning: HomeworkFiles(index: FileIndex.load(root: root, includeIgnored: false))) }
        }
        lock.withLock { entries[root] = (files, asked) }
        return files
    }
}
