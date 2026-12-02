import Foundation

/// Every file Search Everywhere looks at in one checkout, as paths relative
/// to it. In a git repo that's git's view: tracked plus untracked, minus
/// what `.gitignore` excludes (and, with `includeIgnored`, those too).
/// Outside a repo it's a walk that skips hidden folders and the usual
/// dependency / build folders.
public struct FileIndex: Equatable, Sendable {
    public var root: String
    public var paths: [String]
    public var includesIgnored: Bool
    /// The listing hit `limit` and stopped.
    public var truncated: Bool

    public static let limit = 100_000

    /// A file's type for the type filter: its lower-cased extension, ""
    /// for none (`Makefile`, `.gitignore`).
    public static func type(of path: String) -> String {
        (path as NSString).pathExtension.lowercased()
    }

    /// Every type in the index with its file count, most common first.
    public var typeCounts: [(type: String, count: Int)] {
        var counts: [String: Int] = [:]
        for path in paths { counts[Self.type(of: path), default: 0] += 1 }
        return counts.map { (type: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.type < $1.type }
    }

    /// Only the files of `types`; every file when `types` is empty.
    public func filtered(types: Set<String>) -> FileIndex {
        guard !types.isEmpty else { return self }
        var copy = self
        copy.paths = paths.filter { types.contains(Self.type(of: $0)) }
        return copy
    }

    public init(root: String, paths: [String], includesIgnored: Bool = false, truncated: Bool = false) {
        self.root = root
        self.paths = paths
        self.includesIgnored = includesIgnored
        self.truncated = truncated
    }

    /// Runs git or walks the disk: call off the main actor.
    public static func load(root: String, includeIgnored: Bool) -> FileIndex {
        if let listed = gitListing(root: root, includeIgnored: includeIgnored) {
            let fm = FileManager.default
            var isDir: ObjCBool = false
            // `--cached` still lists files deleted from the work tree, and
            // submodules show up as their folder.
            var paths = listed.filter {
                fm.fileExists(atPath: root + "/" + $0, isDirectory: &isDir) && !isDir.boolValue
            }
            let truncated = paths.count > limit
            if truncated { paths.removeSubrange(limit...) }
            return FileIndex(root: root, paths: paths, includesIgnored: includeIgnored, truncated: truncated)
        }
        return walk(root: root, includeIgnored: includeIgnored)
    }

    /// nil outside a git repo.
    static func gitListing(root: String, includeIgnored: Bool) -> [String]? {
        let base = ["--no-optional-locks", "-c", "core.quotePath=false", "ls-files", "-z"]
        let tracked = Worktrees.runGit(args: base + ["--cached", "--others", "--exclude-standard"], cwd: root)
        guard tracked.exit == 0 else { return nil }
        var paths = split(tracked.stdout)
        if includeIgnored {
            let ignored = Worktrees.runGit(args: base + ["--others", "--ignored", "--exclude-standard"], cwd: root)
            if ignored.exit == 0 { paths += split(ignored.stdout) }
        }
        return paths
    }

    private static func split(_ output: String) -> [String] {
        output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
    }

    static let skippedFolders: Set<String> = ["node_modules", ".build", "build", "dist", "target", "Pods", "DerivedData", ".git"]

    private static func walk(root: String, includeIgnored: Bool) -> FileIndex {
        let rootURL = URL(fileURLWithPath: root)
        let options: FileManager.DirectoryEnumerationOptions = includeIgnored ? [] : [.skipsHiddenFiles]
        guard let walker = FileManager.default.enumerator(
            at: rootURL, includingPropertiesForKeys: [.isDirectoryKey], options: options
        ) else { return FileIndex(root: root, paths: []) }
        let prefix = rootURL.standardizedFileURL.path.count + 1
        var paths: [String] = []
        var truncated = false
        for case let url as URL in walker {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDir {
                if url.lastPathComponent == ".git" || (!includeIgnored && skippedFolders.contains(url.lastPathComponent)) {
                    walker.skipDescendants()
                }
                continue
            }
            if paths.count == limit { truncated = true; break }
            paths.append(String(url.standardizedFileURL.path.dropFirst(prefix)))
        }
        paths.sort()
        return FileIndex(root: root, paths: paths, includesIgnored: includeIgnored, truncated: truncated)
    }
}
