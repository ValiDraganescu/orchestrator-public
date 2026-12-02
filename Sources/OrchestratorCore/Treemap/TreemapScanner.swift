import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// What one file contributed to the last scan, and the key that says whether
/// that contribution is still valid.
///
/// `(mtimeNs, size)` is the validity key: a refresh stats every path and only
/// re-reads the ones whose key moved. Nanosecond mtime matters — whole-second
/// mtime would miss a rewrite that lands in the same second as the scan, which
/// is exactly what an editor's save-on-keystroke does.
public struct TreemapFileRecord: Equatable, Sendable {
    public var lines: Int
    public var bytes: Int
    public var mtimeNs: Int64
    public var size: Int64
    public var isBinary: Bool

    public init(lines: Int, bytes: Int, mtimeNs: Int64, size: Int64, isBinary: Bool) {
        self.lines = lines
        self.bytes = bytes
        self.mtimeNs = mtimeNs
        self.size = size
        self.isBinary = isBinary
    }
}

/// Where a scan is, for the UI. Reported through `scan(exclusions:progress:)`
/// from the scanner's own threads — the receiver hops to the main actor.
public enum TreemapScanProgress: Equatable, Sendable {
    /// Asking git (or walking the disk) for the file universe.
    case listing
    /// Stat-ing every kept path against the cache.
    case checking(total: Int)
    /// Counting lines in the files the cache could not vouch for.
    case reading(done: Int, total: Int)
    /// Folding the records into the tree.
    case building

    /// 0…1 when the phase is measurable, nil while it is not.
    public var fraction: Double? {
        guard case .reading(let done, let total) = self, total > 0 else { return nil }
        return min(1, Double(done) / Double(total))
    }

    /// Short label for the status strip.
    public var label: String {
        switch self {
        case .listing: return "Listing files"
        case .checking(let total): return "Checking \(total) files"
        case .reading(let done, let total): return "Reading \(done) of \(total) files"
        case .building: return "Building tree"
        }
    }
}

/// The outcome of one scan: the tree plus the counters the UI reports.
public struct TreemapScanResult {
    public let root: TreemapNode
    public let fileCount: Int
    public let totalLines: Int
    /// Files whose first 8 KB held a NUL — in the tree, but with zero lines.
    public let binaryCount: Int
    /// Paths the exclusion list removed before any file was opened.
    public let excludedCount: Int
}

/// Builds the project treemap: lists the universe, counts lines, aggregates
/// into a `TreemapNode` tree. One instance per project — it owns the cache
/// that makes a refresh cost a `stat` per file instead of a read.
///
/// Pure Foundation/Darwin. Nothing here touches `@Published` state or AppKit;
/// `scan` is `async` and is meant to be driven from a `Task.detached`, never
/// from a view body.
public final class TreemapScanner {

    /// Read concurrency. Fixed at 4 on purpose: APFS collapses above roughly
    /// this width, so `activeProcessorCount` makes a cold scan *slower*, not
    /// faster. Do not turn this into a core count.
    public static let width = 4

    /// One reused read buffer per worker. 1 MiB keeps a typical source file to
    /// a single `read(2)` while staying small enough that four of them are
    /// cheap.
    static let bufferSize = 1 << 20

    /// Only the first 8 KB of a file decides whether it is binary — the same
    /// heuristic git uses, and it folds into the first read for free.
    static let sniffLimit = 8192

    /// Files a worker reads between two progress reports.
    static let progressStride = 25

    /// Files-read tally shared by the workers; a lock because the workers
    /// are plain task-group children, not an actor.
    private final class ProgressCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        /// Adds `n` and reports the new count under the lock, so two
        /// workers' reports arrive in count order (a later report with a
        /// smaller count made the progress go backwards).
        func add(_ n: Int, report: (Int) -> Void) {
            lock.lock(); defer { lock.unlock() }
            value += n
            report(value)
        }
    }

    private let rootPath: String

    /// Relative path → last known record. In memory only, by design: an
    /// on-disk cache would have to be invalidated against a tree that changed
    /// while the app was closed, which costs the same stat pass it saves.
    private var cache: [String: TreemapFileRecord] = [:]

    public init(rootPath: String) {
        self.rootPath = rootPath
    }

    /// Number of cached file records — a test seam, and a cheap way for the UI
    /// to show how much of a refresh was reused.
    public var cacheCount: Int { cache.count }

    // MARK: - Universe

    /// Every file the treemap could draw, as root-relative `/`-separated paths.
    ///
    /// A git repository is listed by git, so the treemap agrees with what the
    /// repository considers part of the project: tracked files plus untracked
    /// ones that aren't ignored. Anything else falls back to a disk walk.
    /// Returns nil when the root itself can't be read.
    public static func listUniverse(rootPath: String) -> [String]? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: rootPath, isDirectory: &isDir), isDir.boolValue
        else { return nil }

        // `-z` because a filename may legally contain a newline; NUL cannot.
        let result = Worktrees.runGit(
            args: ["ls-files", "-z", "--cached", "--others", "--exclude-standard"],
            cwd: rootPath
        )
        if result.exit == 0 {
            let paths = result.stdout
                .split(separator: "\0", omittingEmptySubsequences: true)
                .map(String.init)
            return paths
        }
        // Not a repository (or git is unavailable) — walk the disk instead.
        return walk(rootPath: rootPath)
    }

    /// Recursive walk of regular files under `rootPath`.
    ///
    /// Symlinks are not followed: a link into a parent directory would make
    /// the walk unbounded, and a link to a sibling would double-count. Hidden
    /// files are *included* — deciding what to ignore is the exclusion list's
    /// job, and `.*` is one of its defaults.
    public static func walk(rootPath: String) -> [String] {
        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [],   // hidden files included; exclusions decide
            errorHandler: { _, _ in true }
        ) else { return [] }

        let rootPrefix = rootURL.standardizedFileURL.path
        var paths: [String] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set(keys))
            // A symlink to a directory would otherwise be descended into.
            if values?.isSymbolicLink == true {
                if values?.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            guard values?.isRegularFile == true else { continue }
            let full = url.standardizedFileURL.path
            guard full.hasPrefix(rootPrefix) else { continue }
            var relative = String(full.dropFirst(rootPrefix.count))
            if relative.hasPrefix("/") { relative.removeFirst() }
            if !relative.isEmpty { paths.append(relative) }
        }
        return paths
    }

    // MARK: - Counting

    /// Count newlines and bytes on an already-open fd, reusing `buffer`.
    ///
    /// `read(2)` on a plain fd rather than `Data(contentsOf:)`: no mapping, no
    /// per-file allocation, and one buffer serves a whole worker's queue. The
    /// NUL sniff rides along on the first read — a binary file therefore costs
    /// one read, and its byte total still comes from the loop so the tree can
    /// show its size.
    public static func count(fd: Int32, buffer: inout [UInt8]) -> (lines: Int, bytes: Int, isBinary: Bool) {
        var lines = 0
        var bytes = 0
        var isBinary = false
        var first = true

        buffer.withUnsafeMutableBufferPointer { raw in
            guard let base = raw.baseAddress else { return }
            while true {
                let n = read(fd, base, raw.count)
                if n <= 0 { break }
                let got = Int(n)
                bytes += got

                if first {
                    first = false
                    let sniff = min(got, sniffLimit)
                    for i in 0..<sniff where base[i] == 0 {
                        isBinary = true
                        break
                    }
                    if isBinary {
                        // Keep reading for the byte total, but stop counting
                        // lines — a binary file has none worth drawing.
                        continue
                    }
                }
                if isBinary { continue }
                for i in 0..<got where base[i] == 0x0A { lines += 1 }
            }
        }
        if isBinary { lines = 0 }
        return (lines, bytes, isBinary)
    }

    /// `stat(2)` for the two fields the cache keys on.
    private static func statKey(_ fullPath: String) -> (mtimeNs: Int64, size: Int64)? {
        var st = stat()
        guard fullPath.withCString({ stat($0, &st) }) == 0 else { return nil }
        let mtimeNs = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        return (mtimeNs, Int64(st.st_size))
    }

    /// Open, count, close. Nil when the file can't be opened — an unreadable
    /// file is skipped entirely rather than drawn as an empty one.
    private static func readRecord(
        relativePath: String,
        rootPath: String,
        key: (mtimeNs: Int64, size: Int64),
        buffer: inout [UInt8]
    ) -> TreemapFileRecord? {
        let full = rootPath + "/" + relativePath
        let fd = full.withCString { open($0, O_RDONLY) }
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let counted = count(fd: fd, buffer: &buffer)
        return TreemapFileRecord(
            lines: counted.lines,
            bytes: counted.bytes,
            mtimeNs: key.mtimeNs,
            size: key.size,
            isBinary: counted.isBinary
        )
    }

    // MARK: - Scan

    /// List → exclude → stat → read what changed → build the tree.
    ///
    /// Safe to call from a detached task; the cache is only touched on the way
    /// in and on the way out, both on this call's own actor-free path, and a
    /// scanner belongs to exactly one project.
    ///
    /// `progress` is called from the scanning threads (never the main
    /// actor): once per phase, and while reading at most every
    /// `progressStride` files per worker, so a big project reports a few
    /// hundred times rather than once per file.
    public func scan(
        exclusions: TreemapExclusions.Compiled,
        progress: (@Sendable (TreemapScanProgress) -> Void)? = nil
    ) async -> TreemapScanResult {
        let root = rootPath
        progress?(.listing)
        guard let universe = TreemapScanner.listUniverse(rootPath: root) else {
            return TreemapScanResult(
                root: TreemapNode(name: (root as NSString).lastPathComponent, path: "", isDir: true),
                fileCount: 0, totalLines: 0, binaryCount: 0, excludedCount: 0
            )
        }

        // 1. Exclusions, before a single file is opened.
        var kept: [String] = []
        kept.reserveCapacity(universe.count)
        var excludedCount = 0
        for path in universe {
            if TreemapExclusions.isExcluded(path, exclusions) {
                excludedCount += 1
            } else {
                kept.append(path)
            }
        }

        // 2. Stat everything; split into "cache still valid" and "must read".
        //    A vanished file (stat fails) drops out of the universe here.
        progress?(.checking(total: kept.count))
        var records: [String: TreemapFileRecord] = [:]
        records.reserveCapacity(kept.count)
        var pending: [(path: String, key: (mtimeNs: Int64, size: Int64))] = []
        for path in kept {
            guard let key = TreemapScanner.statKey(root + "/" + path) else { continue }
            if let cached = cache[path], cached.mtimeNs == key.mtimeNs, cached.size == key.size {
                records[path] = cached
            } else {
                pending.append((path, key))
            }
        }

        // 3. Read the changed ones across exactly `width` workers, each owning
        //    one reused buffer and striding through the work list.
        if !pending.isEmpty {
            let work = pending
            let total = work.count
            let counter = ProgressCounter()
            progress?(.reading(done: 0, total: total))
            let fresh = await withTaskGroup(
                of: [(String, TreemapFileRecord)].self,
                returning: [(String, TreemapFileRecord)].self
            ) { group in
                for worker in 0..<TreemapScanner.width {
                    group.addTask {
                        var buffer = [UInt8](repeating: 0, count: TreemapScanner.bufferSize)
                        var out: [(String, TreemapFileRecord)] = []
                        var i = worker
                        var sinceReport = 0
                        while i < work.count {
                            let item = work[i]
                            if let record = TreemapScanner.readRecord(
                                relativePath: item.path, rootPath: root,
                                key: item.key, buffer: &buffer
                            ) {
                                out.append((item.path, record))
                            }
                            i += TreemapScanner.width
                            sinceReport += 1
                            if sinceReport == TreemapScanner.progressStride || i >= work.count {
                                counter.add(sinceReport) { progress?(.reading(done: $0, total: total)) }
                                sinceReport = 0
                            }
                        }
                        return out
                    }
                }
                var all: [(String, TreemapFileRecord)] = []
                for await chunk in group { all.append(contentsOf: chunk) }
                return all
            }
            for (path, record) in fresh { records[path] = record }
        }

        // 4. Drop cache entries for paths that left the universe, and adopt
        //    this scan's records wholesale.
        cache = records

        progress?(.building)
        return TreemapScanner.buildTree(rootPath: root, records: records, excludedCount: excludedCount)
    }

    // MARK: - Tree building

    /// Fold the flat `path → record` map into the node tree: create each
    /// directory once, attach files, aggregate bottom-up, sort by lines, then
    /// stamp the top-level folder index that drives the hue.
    static func buildTree(
        rootPath: String,
        records: [String: TreemapFileRecord],
        excludedCount: Int
    ) -> TreemapScanResult {
        let root = TreemapNode(name: (rootPath as NSString).lastPathComponent, path: "", isDir: true)
        var dirs: [String: TreemapNode] = ["": root]

        /// Directory node for a relative path, creating the chain as needed.
        func directory(_ path: String) -> TreemapNode {
            if let hit = dirs[path] { return hit }
            let parentPath = (path as NSString).deletingLastPathComponent
            let parent = directory(parentPath)
            let node = TreemapNode(
                name: (path as NSString).lastPathComponent, path: path, isDir: true)
            node.parent = parent
            parent.children.append(node)
            dirs[path] = node
            return node
        }

        var binaryCount = 0
        for path in records.keys.sorted() {
            guard let record = records[path] else { continue }
            if record.isBinary { binaryCount += 1 }
            let parentPath = (path as NSString).deletingLastPathComponent
            let parent = directory(parentPath)
            let file = TreemapNode(
                name: (path as NSString).lastPathComponent, path: path, isDir: false)
            file.lines = record.lines
            file.bytes = record.bytes
            file.fileCount = 1
            file.parent = parent
            parent.children.append(file)
        }

        aggregate(root)
        // Hue key: every node under `root/Sources` gets the same index as
        // `Sources`. Files sitting directly in the root have no folder
        // ancestor, so they keep -1 alongside the root.
        for (index, child) in root.children.enumerated() where child.isDir {
            stamp(child, index)
        }
        return TreemapScanResult(
            root: root,
            fileCount: records.count,
            totalLines: root.lines,
            binaryCount: binaryCount,
            excludedCount: excludedCount
        )
    }

    /// Bottom-up sum, then children sorted by lines descending (name breaks
    /// ties so the layout is stable between refreshes).
    @discardableResult
    private static func aggregate(_ node: TreemapNode) -> (lines: Int, bytes: Int, files: Int) {
        guard node.isDir else { return (node.lines, node.bytes, node.fileCount) }
        var lines = 0, bytes = 0, files = 0
        for child in node.children {
            let sub = aggregate(child)
            lines += sub.lines; bytes += sub.bytes; files += sub.files
        }
        node.lines = lines; node.bytes = bytes; node.fileCount = files
        node.children.sort { a, b in
            a.lines != b.lines ? a.lines > b.lines : a.name < b.name
        }
        return (lines, bytes, files)
    }

    private static func stamp(_ node: TreemapNode, _ index: Int) {
        node.topIndex = index
        for child in node.children { stamp(child, index) }
    }
}
