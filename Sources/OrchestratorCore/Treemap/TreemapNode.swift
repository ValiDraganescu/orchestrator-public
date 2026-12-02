import Foundation

/// One node of the project treemap: a file, a folder, or the root.
///
/// A reference type, deliberately — the layout walks up to a node's ancestors
/// (breadcrumbs, the hue of its top-level folder) and a value type would force
/// either index paths or a second parallel structure. `parent` is `weak`, so
/// the tree owns its children downward and the back-links never retain.
///
/// Aggregation is bottom-up: a folder's `lines`, `bytes` and `fileCount` are
/// the sums of its subtree, and `children` are sorted by `lines` descending
/// once aggregation is done. Zero-line nodes are kept here — the layout is
/// what skips them, so a later view can still report "N files, no lines".
public final class TreemapNode: Identifiable, Hashable {

    public let id = UUID()

    /// Last path component; the root's name is the project folder's name.
    public let name: String

    /// Path relative to the scan root, `/`-separated, `""` for the root.
    public let path: String

    public let isDir: Bool

    /// Newline (0x0A) count for a file; the subtree's sum for a folder.
    /// Binary files and unreadable-but-listed files are zero.
    public internal(set) var lines: Int = 0

    /// Size in bytes for a file; the subtree's sum for a folder.
    public internal(set) var bytes: Int = 0

    /// 1 for a file; the number of files in the subtree for a folder.
    public internal(set) var fileCount: Int = 0

    /// Sorted by `lines` descending after aggregation.
    public internal(set) var children: [TreemapNode] = []

    public weak var parent: TreemapNode?

    /// Index of this node's top-level **folder** ancestor among `root.children`
    /// — the hue key, so everything under `Sources/` shares one colour.
    /// `-1` for the root itself and for files sitting directly in the root.
    public internal(set) var topIndex: Int = -1

    init(name: String, path: String, isDir: Bool) {
        self.name = name
        self.path = path
        self.isDir = isDir
    }

    // MARK: - Position in the tree

    /// 0 for the root, 1 for its children, and so on.
    public var depth: Int {
        var d = 0
        var cursor = parent
        while let node = cursor {
            d += 1
            cursor = node.parent
        }
        return d
    }

    /// This node's ancestors, root first, excluding the node itself.
    public var ancestors: [TreemapNode] {
        var chain: [TreemapNode] = []
        var cursor = parent
        while let node = cursor {
            chain.append(node)
            cursor = node.parent
        }
        return chain.reversed()
    }

    // MARK: - Lookup

    /// Find a descendant by its root-relative path. `""` returns the receiver.
    /// Walks one path component at a time, so it costs the depth of the path,
    /// not the size of the tree.
    public func node(atPath relativePath: String) -> TreemapNode? {
        let trimmed = relativePath.hasPrefix("/") ? String(relativePath.dropFirst()) : relativePath
        if trimmed.isEmpty { return self }
        var cursor = self
        for component in trimmed.split(separator: "/") {
            guard let next = cursor.children.first(where: { $0.name == component }) else { return nil }
            cursor = next
        }
        return cursor
    }

    // MARK: - Hashable

    public static func == (lhs: TreemapNode, rhs: TreemapNode) -> Bool { lhs === rhs }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}
