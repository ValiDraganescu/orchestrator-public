import Foundation

/// PROTOTYPE — throwaway. One node per folder or file; area = `lines`.
final class Node: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let path: String        // relative to the scanned root ("" for root)
    let isDir: Bool
    var lines = 0
    var bytes = 0
    var fileCount = 0
    var children: [Node] = []
    weak var parent: Node?
    /// Index of the top-level ancestor, used for the hue. Root = -1.
    var topIndex = -1

    init(name: String, path: String, isDir: Bool) {
        self.name = name; self.path = path; self.isDir = isDir
    }

    static func == (a: Node, b: Node) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    var depth: Int { parent.map { $0.depth + 1 } ?? 0 }
    var ancestors: [Node] {
        var out: [Node] = []
        var n: Node? = self
        while let cur = n { out.insert(cur, at: 0); n = cur.parent }
        return out
    }
}

enum Scanner {
    static let excludedNames: Set<String> = ["node_modules", "dist", "build", ".build"]

    static func scan(root: URL) -> Node {
        let paths = listFiles(root: root)
        let tree = Node(name: root.lastPathComponent, path: "", isDir: true)
        var dirs: [String: Node] = ["": tree]
        var buf = [UInt8](repeating: 0, count: 1 << 20)

        for rel in paths {
            let parts = rel.split(separator: "/").map(String.init)
            if parts.contains(where: { $0.hasPrefix(".") || excludedNames.contains($0) }) { continue }
            guard let (lines, bytes) = count(url: root.appendingPathComponent(rel), buf: &buf) else { continue }
            var parentPath = ""
            var parent = tree
            for (i, part) in parts.enumerated() {
                let isLast = i == parts.count - 1
                let p = parentPath.isEmpty ? part : parentPath + "/" + part
                if isLast {
                    let f = Node(name: part, path: p, isDir: false)
                    f.lines = lines; f.bytes = bytes; f.fileCount = 1
                    f.parent = parent
                    parent.children.append(f)
                } else if let d = dirs[p] {
                    parent = d
                } else {
                    let d = Node(name: part, path: p, isDir: true)
                    d.parent = parent
                    parent.children.append(d)
                    dirs[p] = d
                    parent = d
                }
                parentPath = p
            }
        }
        aggregate(tree)
        for (i, top) in tree.children.enumerated() { stamp(top, index: top.isDir ? i : -1) }
        return tree
    }

    private static func aggregate(_ n: Node) {
        guard n.isDir else { return }
        for c in n.children { aggregate(c) }
        n.lines = n.children.reduce(0) { $0 + $1.lines }
        n.bytes = n.children.reduce(0) { $0 + $1.bytes }
        n.fileCount = n.children.reduce(0) { $0 + $1.fileCount }
        n.children.sort { $0.lines > $1.lines }
    }

    private static func stamp(_ n: Node, index: Int) {
        n.topIndex = index
        for c in n.children { stamp(c, index: index) }
    }

    private static func listFiles(root: URL) -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", root.path, "ls-files", "-z", "--cached", "--others", "--exclude-standard"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return walk(root: root) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return walk(root: root) }
        return data.split(separator: 0).compactMap { String(data: Data($0), encoding: .utf8) }
    }

    private static func walk(root: URL) -> [String] {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [String] = []
        for case let u as URL in e where (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            out.append(String(u.path.dropFirst(root.path.count + 1)))
        }
        return out
    }

    /// Newline count + byte size; nil when the file is binary (NUL in the first 8 KB) or unreadable.
    private static func count(url: URL, buf: inout [UInt8]) -> (Int, Int)? {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var lines = 0, bytes = 0, first = true
        while true {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            if first {
                first = false
                if buf[0..<min(n, 8192)].contains(0) { return nil }
            }
            for i in 0..<n where buf[i] == 0x0A { lines += 1 }
            bytes += n
        }
        return (lines, bytes)
    }
}
