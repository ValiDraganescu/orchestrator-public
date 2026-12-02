import Foundation

/// A file the scanner found and parsed (or failed to).
public struct ScannedFile: Hashable, Sendable {
    /// Relative to the checkout.
    public var path: String
    public var kind: LockfileKind
    public var itemCount: Int
}

public struct LockfileScanResult: Sendable {
    public var items: [InventoryItem]
    public var files: [ScannedFile]
    public var problems: [InventoryProblem]
    /// The Dockerfile paths compose services build (relative to the
    /// checkout), so the project inventory can tie them to a service.
    public var composeBuilds: [String]

    public init(items: [InventoryItem] = [], files: [ScannedFile] = [], problems: [InventoryProblem] = [], composeBuilds: [String] = []) {
        self.items = items
        self.files = files
        self.problems = problems
        self.composeBuilds = composeBuilds
    }
}

/// Walks one checkout for lockfiles, Dockerfiles and compose files (spec
/// §8: depth ≤ 5, skipping `.git`, `node_modules`, `.build`, `Vendor`,
/// `vendor`, `Pods`, `DerivedData`, `target`, `dist`, hidden directories
/// and any nested checkout of its own), parses each with the manifest
/// beside it, and reports per-file problems without failing the scan.
/// Runs off the calling actor.
public enum LockfileScanner {
    public static let maxDepth = 5

    public static func scan(checkoutPath: String, projectID: UUID) async -> LockfileScanResult {
        let root = normalized(checkoutPath)
        let scope = InventoryScope.checkout(projectID: projectID, checkoutPath: root)
        return await Task.detached(priority: .utility) {
            scanSync(root: root, scope: scope)
        }.value
    }

    /// The same, synchronously (tests, and callers already off main).
    public static func scanSync(root: String, scope: InventoryScope) -> LockfileScanResult {
        parse(paths: findTrackedFiles(root: root), scope: scope) { readText((root as NSString).appendingPathComponent($0)) }
    }

    /// The parse half: each tracked path (relative) parsed with the manifest
    /// beside it, both read through `read` (the disk, or a git tree:
    /// `DependencyChanges`). A path `read` can't return is a problem.
    public static func parse(paths: [String], scope: InventoryScope, read: (String) -> String?) -> LockfileScanResult {
        var result = LockfileScanResult()
        for relative in paths {
            guard let kind = LockfileKind.match(fileName: (relative as NSString).lastPathComponent) else { continue }
            guard let text = read(relative) else {
                result.problems.append(InventoryProblem(source: relative, message: "could not read the file"))
                continue
            }
            let dir = (relative as NSString).deletingLastPathComponent
            let manifest = kind.manifestFileNames.lazy
                .map { dir.isEmpty ? $0 : (dir as NSString).appendingPathComponent($0) }
                .compactMap(read)
                .first
            let context = ParseContext(scope: scope, source: relative)
            do {
                let items = try LockfileParsers.parse(kind: kind, text: text, manifest: manifest, context: context)
                result.items += items
                result.files.append(ScannedFile(path: relative, kind: kind, itemCount: items.count))
                if kind == .compose, let services = try? ComposeFileParser.parse(text) {
                    for s in services {
                        if let d = s.buildDockerfile { result.composeBuilds.append(dir.isEmpty ? d : (dir as NSString).appendingPathComponent(d)) }
                    }
                }
            } catch {
                result.problems.append(InventoryProblem(source: relative, message: "\(error)"))
            }
        }
        return result
    }

    /// Relative paths of every tracked file under `root`, sorted.
    public static func findTrackedFiles(root: String) -> [String] {
        var found: [String] = []
        walk(root: root, relative: "", depth: 0, into: &found)
        return found.sorted()
    }

    private static func walk(root: String, relative: String, depth: Int, into found: inout [String]) {
        let fm = FileManager.default
        let dir = relative.isEmpty ? root : (root as NSString).appendingPathComponent(relative)
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
        // A nested checkout (worktree or submodule) has its own `.git`.
        if depth > 0 && names.contains(".git") { return }
        for name in names.sorted() {
            let rel = relative.isEmpty ? name : relative + "/" + name
            let abs = (dir as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: abs, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if depth + 1 > maxDepth || InventorySkips.skips(directoryName: name) { continue }
                // Don't follow symlinked directories (loops, other checkouts).
                if let attrs = try? fm.attributesOfItem(atPath: abs), attrs[.type] as? FileAttributeType == .typeSymbolicLink { continue }
                walk(root: root, relative: rel, depth: depth + 1, into: &found)
            } else if LockfileKind.match(fileName: name) != nil {
                found.append(rel)
            }
        }
    }

    static func readText(_ path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func normalized(_ path: String) -> String {
        var p = (path as NSString).standardizingPath
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }
}
