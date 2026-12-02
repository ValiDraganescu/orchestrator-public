import Foundation

/// What an agent wrote in its feature's docs files in a turn (D7): `feature.md`,
/// `decisions.md` and every file under `design/`.
///
/// How "new" is known: the check keeps, per terminal and feature, the lines each of those
/// files had at that terminal's previous check (a prompt's or a Stop's). The new text is every
/// line now there more often than then. The first check of a terminal in an app run only takes
/// the snapshot. For Claude Code the turn's own `Write` / `Edit` inputs on those files
/// (`HomeworkTurnText.Turn.written`) are added, so a first turn is not missed; for Grok, and
/// for edits made through Bash, the snapshot is what tells.
///
/// In memory only, on the checker's lane of the project: no lock of its own.
final class HomeworkDocsText {
    private struct Key: Hashable {
        let terminal: UUID
        let feature: String
    }

    private var snapshots: [Key: [String: [Substring: Int]]] = [:]

    /// The feature's files the check reads, as real paths.
    static func files(of folder: URL) -> [String] {
        let fm = FileManager.default
        var out = ["feature.md", "decisions.md"].map { folder.appendingPathComponent($0).path }
        let design = folder.appendingPathComponent("design", isDirectory: true)
        for name in (try? fm.contentsOfDirectory(atPath: design.path))?.sorted() ?? [] where !name.hasPrefix(".") {
            out.append(design.appendingPathComponent(name).path)
        }
        return out.filter { var dir: ObjCBool = false; return fm.fileExists(atPath: $0, isDirectory: &dir) && !dir.boolValue }
            .map(KnowledgeUsageClassifier.Resolver.realPath)
    }

    /// The lines new in the feature's files since `terminal`'s previous check; "" on its first.
    func newText(terminal: UUID, feature: String, folder: URL) -> String {
        let key = Key(terminal: terminal, feature: feature)
        var now: [String: [Substring: Int]] = [:]
        var added: [Substring] = []
        let before = snapshots[key]
        for path in Self.files(of: folder) {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            var counts: [Substring: Int] = [:]
            let old = before?[path] ?? [:]
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                counts[line, default: 0] += 1
                // In the file's order: a line beyond the count it had before is new.
                if before != nil, counts[line, default: 0] > old[line, default: 0] { added.append(line) }
            }
            now[path] = counts
        }
        snapshots[key] = now
        return added.joined(separator: "\n")
    }

    func forget(terminal: UUID) {
        snapshots = snapshots.filter { $0.key.terminal != terminal }
    }
}
