import Foundation

/// The launcher's own index of the files in the home folder: every name,
/// in memory, searched in a few milliseconds. Not Spotlight, because
/// Spotlight can be off or half built (on the Mac this was written on it
/// held nothing of the home folder), and then a launcher finds nothing.
///
/// A walk with `readdir` on a background queue (about 20 s for 1.4 million
/// entries), done again when the launcher opens and the last one is older
/// than `maxAge`. Names live in one byte buffer, not a million Strings.
///
/// Left out: hidden files and folders, `~/Library` (iCloud Drive is put
/// back), dependency and build folders, and the inside of packages
/// (`.app`, `.photoslibrary`, `.xcodeproj`…: the package itself is listed).
public final class LauncherFileIndex: @unchecked Sendable {
    public static let shared = LauncherFileIndex()

    public struct Hit: Sendable, Hashable {
        public let path: String
        public let name: String
        public let isFolder: Bool
    }

    struct Snapshot {
        /// Names as written, each ended by a 0 byte.
        var names: [UInt8] = []
        /// The same bytes with A-Z lowered: same offsets.
        var lower: [UInt8] = []
        /// Where each entry's name starts; one more at the end.
        var offsets: [UInt32] = [0]
        /// Each entry's folder, an index into `folders`. Negative: the entry is a folder.
        var parents: [Int32] = []
        var folders: [String] = []
        var count: Int { parents.count }
    }

    public static let maxAge: TimeInterval = 20 * 60
    static let maxEntries = 4_000_000

    static let skippedNames: Set<String> = [
        "node_modules", "DerivedData", "Pods", "__pycache__", "venv", "bower_components", "Carthage",
    ]
    static let packageExtensions: Set<String> = [
        "app", "photoslibrary", "musiclibrary", "tvlibrary", "framework", "bundle", "xcodeproj", "xcworkspace",
        "xcassets", "playground", "rtfd", "pages", "numbers", "key", "sketch", "fcpbundle", "logicx", "band",
        "imovielibrary", "theater", "dsym", "xcarchive", "pkg", "plugin", "kext", "appex", "docc", "scnassets",
        "lproj", "xcframework", "photosasset", "aplibrary", "noindex",
    ]

    private let lock = NSLock()
    private var snapshot = Snapshot()
    private var builtAt: Date?
    private var building = false
    private let queue = DispatchQueue(label: "launcher.fileindex", qos: .utility)
    private let searchQueue = DispatchQueue(label: "launcher.filesearch", qos: .userInitiated)

    /// False until the first walk finished.
    public var isReady: Bool {
        lock.lock(); defer { lock.unlock() }
        return builtAt != nil
    }

    public var entryCount: Int {
        lock.lock(); defer { lock.unlock() }
        return snapshot.count
    }

    /// Walks again when there is no index or it is older than `maxAge`.
    /// `done` runs on main when a walk ends.
    public func refreshIfStale(done: (@MainActor @Sendable () -> Void)? = nil) {
        lock.lock()
        let fresh = builtAt.map { -$0.timeIntervalSinceNow < Self.maxAge } ?? false
        if building || fresh { lock.unlock(); return }
        building = true
        lock.unlock()
        queue.async {
            let started = Date()
            let next = Self.walk(roots: Self.roots())
            self.lock.lock()
            self.snapshot = next
            self.builtAt = Date()
            self.building = false
            self.lock.unlock()
            Log.info("Launcher: indexed \(next.count) files in \(next.folders.count) folders, \(Int(-started.timeIntervalSinceNow * 1000)) ms")
            if let done { Task { @MainActor in done() } }
        }
    }

    static func roots() -> [String] {
        let home = NSHomeDirectory()
        var roots = [home]
        let iCloud = "\(home)/Library/Mobile Documents/com~apple~CloudDocs"
        if FileManager.default.fileExists(atPath: iCloud) { roots.append(iCloud) }
        return roots
    }

    static func walk(roots: [String]) -> Snapshot {
        var s = Snapshot()
        s.names.reserveCapacity(8 << 20)
        s.lower.reserveCapacity(8 << 20)
        let home = NSHomeDirectory()
        var stack: [Int32] = []
        for root in roots {
            s.folders.append(root)
            stack.append(Int32(s.folders.count - 1))
        }
        while let folderIndex = stack.popLast(), s.count < maxEntries {
            let folder = s.folders[Int(folderIndex)]
            guard let dir = opendir(folder) else { continue }
            defer { closedir(dir) }
            while let entry = readdir(dir) {
                let type = entry.pointee.d_type
                guard type == DT_DIR || type == DT_REG else { continue }
                let length = Int(entry.pointee.d_namlen)
                let isFolder = type == DT_DIR
                var descend = isFolder
                let skip: Bool = withUnsafePointer(to: &entry.pointee.d_name) { raw in
                    raw.withMemoryRebound(to: UInt8.self, capacity: length + 1) { bytes in
                        if bytes[0] == UInt8(ascii: ".") { return true }
                        let buffer = UnsafeBufferPointer(start: bytes, count: length)
                        if isFolder {
                            let name = String(decoding: buffer, as: UTF8.self)
                            if skippedNames.contains(name) { return true }
                            if name == "Library", folder == home { return true }
                            // Go's module cache: a copy of every dependency.
                            if name == "pkg", folder == home + "/go" { return true }
                            let ext = (name as NSString).pathExtension.lowercased()
                            if !ext.isEmpty, packageExtensions.contains(ext) {
                                // Apps are the app list's; other packages are one row.
                                if ext == "app" || ext == "lproj" || ext == "noindex" { return true }
                                descend = false
                            }
                            if descend {
                                s.folders.append(folder + "/" + name)
                                stack.append(Int32(s.folders.count - 1))
                            }
                        }
                        s.names.append(contentsOf: buffer)
                        s.names.append(0)
                        for byte in buffer { s.lower.append(byte >= 65 && byte <= 90 ? byte + 32 : byte) }
                        s.lower.append(0)
                        return false
                    }
                }
                if skip { continue }
                s.offsets.append(UInt32(s.names.count))
                s.parents.append(isFolder ? -folderIndex - 1 : folderIndex)
            }
        }
        return s
    }

    /// The best `limit` files for the typed words. Empty for under two letters.
    public func search(_ text: String, limit: Int = 24) async -> [Hit] {
        let typed = text.trimmingCharacters(in: .whitespaces)
        guard typed.count >= 2 else { return [] }
        return await withCheckedContinuation { continuation in
            searchQueue.async { continuation.resume(returning: self.run(typed: typed, limit: limit)) }
        }
    }

    private func run(typed: String, limit: Int) -> [Hit] {
        lock.lock()
        let s = snapshot
        lock.unlock()
        guard s.count > 0 else { return [] }
        let words = typed.lowercased().split(separator: " ").map { Array($0.utf8) }.sorted { $0.count > $1.count }
        guard let first = words.first else { return [] }
        let folded = LauncherMatch.fold(typed)

        // Find the longest word anywhere in the buffer, then check the
        // entry it fell in for the others.
        var starts: [Int] = []   // entries whose name starts with it
        var others: [Int] = []
        s.lower.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            var from = 0
            let total = buffer.count
            while from < total, starts.count + others.count < 60_000 {
                guard let found = memmem(base + from, total - from, first, first.count) else { break }
                let position = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
                // The entry holding `position`: the last offset at or before it.
                var lo = 0, hi = s.count - 1
                while lo < hi {
                    let mid = (lo + hi + 1) / 2
                    if Int(s.offsets[mid]) <= position { lo = mid } else { hi = mid - 1 }
                }
                let start = Int(s.offsets[lo]), end = Int(s.offsets[lo + 1]) - 1
                var all = position + first.count <= end
                if all {
                    for word in words.dropFirst() where memmem(base + start, end - start, word, word.count) == nil { all = false; break }
                }
                if all { if position == start { starts.append(lo) } else { others.append(lo) } }
                from = end + 1
            }
        }
        // Score a bounded number: names that start with the word first.
        let candidates = starts.prefix(4000) + others.prefix(4000)
        var scored: [(score: Int, index: Int, name: String)] = []
        scored.reserveCapacity(candidates.count)
        for index in candidates {
            let start = Int(s.offsets[index]), end = Int(s.offsets[index + 1]) - 1
            let name = String(decoding: s.names[start ..< end], as: UTF8.self)
            guard let score = LauncherMatch.score(query: folded, name: LauncherMatch.fold(name)) else { continue }
            scored.append((score, index, name))
        }
        scored.sort { $0.score > $1.score }
        // The date only for the best of them: one stat each.
        var ranked: [(score: Int, hit: Hit)] = []
        for item in scored.prefix(300) {
            let parent = s.parents[item.index]
            let isFolder = parent < 0
            let folder = s.folders[Int(isFolder ? -parent - 1 : parent)]
            let path = folder + "/" + item.name
            var info = stat()
            guard stat(path, &info) == 0 else { continue }   // gone since the walk
            let changed = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
            let depth = path.utf8.reduce(0) { $1 == UInt8(ascii: "/") ? $0 + 1 : $0 }
            // A git worktree's copy goes after the checkout's own file.
            let copy = path.contains("-worktrees/") ? 50 : 0
            ranked.append((item.score + Self.recency(changed) - min(60, depth * 4) - copy, Hit(path: path, name: item.name, isFolder: isFolder)))
        }
        ranked.sort { $0.score != $1.score ? $0.score > $1.score : $0.hit.path.count < $1.hit.path.count }
        // The same name in ten checkouts would fill the list: two of each.
        var seen: [String: Int] = [:]
        var out: [Hit] = []
        for item in ranked where out.count < limit {
            seen[item.hit.name, default: 0] += 1
            if seen[item.hit.name, default: 0] <= 2 { out.append(item.hit) }
        }
        return out
    }

    /// A file changed this month beats a slightly better name.
    static func recency(_ date: Date) -> Int {
        let days = -date.timeIntervalSinceNow / 86400
        if days < 2 { return 120 }
        if days < 14 { return 80 }
        if days < 60 { return 40 }
        return 0
    }
}
