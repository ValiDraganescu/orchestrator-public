import Foundation

/// A file whose name (or path) matches the query.
public struct NameResult: Equatable, Sendable {
    /// Relative to the checkout.
    public var path: String
    public var score: Int
    /// Matched character offsets in the file name and in its folder path.
    public var nameRanges: [Range<Int>]
    public var folderRanges: [Range<Int>]

    public var name: String { (path as NSString).lastPathComponent }
    public var folder: String { (path as NSString).deletingLastPathComponent }
}

/// Search Everywhere's engine over a `FileIndex`: names ranked in one pass,
/// text streamed file by file. Pure and thread-safe; callers run it off
/// the main actor.
public enum FileSearch {
    public static let maxNameResults = 60
    public static let maxContentFiles = 300

    /// Best first: score, then recently opened, then shorter path.
    /// `recent` holds relative paths, most recent first.
    public static func names(_ query: String, in index: FileIndex, recent: [String] = [], limit: Int = maxNameResults) -> (results: [NameResult], total: Int) {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return ([], 0) }
        let byPath = NameMatcher.isPathQuery(trimmed)
        let recentRank = Dictionary(recent.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var results: [NameResult] = []
        for path in index.paths {
            let name = (path as NSString).lastPathComponent
            let target = NameMatcher.searchable(byPath ? path : name, for: trimmed)
            guard var match = NameMatcher.match(trimmed, in: target) else { continue }
            if let rank = recentRank[path] { match.score += max(150 - rank * 5, 50) }
            match.score -= path.count / 8
            var nameRanges = match.ranges
            var folderRanges: [Range<Int>] = []
            if byPath {
                let offset = path.count - name.count
                folderRanges = match.ranges.compactMap { r in
                    r.lowerBound < offset - 1 ? r.lowerBound..<min(r.upperBound, offset - 1) : nil
                }
                nameRanges = match.ranges.compactMap { r in
                    r.upperBound > offset ? max(r.lowerBound, offset) - offset..<r.upperBound - offset : nil
                }
            }
            results.append(NameResult(path: path, score: match.score, nameRanges: nameRanges, folderRanges: folderRanges))
        }
        let total = results.count
        results.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.path.count != b.path.count { return a.path.count < b.path.count }
            return a.path < b.path
        }
        if results.count > limit { results.removeSubrange(limit...) }
        return (results, total)
    }

    /// Searches every indexed file's text, in parallel chunks, calling
    /// `batch` with each chunk's hits in index order. Stops early when
    /// `isCancelled` turns true or `maxContentFiles` files have matched.
    /// Returns the number of files searched.
    @discardableResult
    public static func content(
        _ pattern: ContentPattern,
        in index: FileIndex,
        chunkSize: Int = 64,
        isCancelled: @Sendable () -> Bool,
        batch: ([ContentFileHits]) -> Void
    ) -> Int {
        let root = URL(fileURLWithPath: index.root)
        let paths = index.paths
        var searched = 0
        var found = 0
        var start = 0
        while start < paths.count {
            if isCancelled() { break }
            let chunk = Array(paths[start..<min(start + chunkSize, paths.count)])
            let slots = ResultSlots(count: chunk.count)
            DispatchQueue.concurrentPerform(iterations: chunk.count) { i in
                if isCancelled() { return }
                let url = root.appendingPathComponent(chunk[i])
                slots.set(i, ContentSearch.search(file: url, relativePath: chunk[i], pattern: pattern))
            }
            searched += chunk.count
            start += chunkSize
            var hits = slots.values.compactMap { $0 }
            if found + hits.count > maxContentFiles { hits.removeSubrange((maxContentFiles - found)...) }
            found += hits.count
            if !hits.isEmpty, !isCancelled() { batch(hits) }
            if found >= maxContentFiles { break }
        }
        return searched
    }

    /// Fixed slots written from `concurrentPerform`, each index by one
    /// iteration only.
    private final class ResultSlots: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [ContentFileHits?]

        init(count: Int) { storage = Array(repeating: nil, count: count) }

        func set(_ i: Int, _ value: ContentFileHits?) {
            lock.lock()
            storage[i] = value
            lock.unlock()
        }

        var values: [ContentFileHits?] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }
}
