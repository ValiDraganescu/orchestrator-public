import Foundation

// One file's diff as rows to show, parsed from `git diff` output: the one
// model every diff in the app uses (the Pull Requests workspace, the file
// viewer's Changes), drawn by the one diff view (`Views/Diff/`).

/// One file's diff: hunks of context, added and removed lines with their
/// old and new line numbers.
public struct FileDiff: Hashable, Sendable {
    /// Lines of context for "the whole file": `git diff -U<this>` keeps
    /// every unchanged line, so the diff is the file with its changes.
    public static let wholeFileContext = 100_000_000

    public struct Line: Hashable, Sendable {
        public enum Kind: Sendable { case context, added, removed }
        public var kind: Kind
        public var oldNumber: Int?
        public var newNumber: Int?
        public var text: String
        public init(kind: Kind, oldNumber: Int?, newNumber: Int?, text: String) {
            self.kind = kind
            self.oldNumber = oldNumber
            self.newNumber = newNumber
            self.text = text
        }
    }
    public struct Hunk: Hashable, Sendable {
        public var header: String
        public var lines: [Line]
        public init(header: String, lines: [Line]) {
            self.header = header
            self.lines = lines
        }
    }
    public var path: String
    public var hunks: [Hunk]
    public init(path: String, hunks: [Hunk]) {
        self.path = path
        self.hunks = hunks
    }
}

// Parser for one file's `git diff` output (unified format) into `FileDiff`
// with old/new line numbers per line, so a finding's `line` (in the head)
// can be placed under its hunk and so the workspace can show the diff.
//
// Handles: the `diff --git` / `index` / `---` / `+++` / `new file` /
// `deleted file` / `rename` / `Binary files` preambles (skipped), `@@ -a,b
// +c,d @@ context` hunk headers (a count of 1 may be omitted), `\ No newline
// at end of file` markers (dropped), and ` `, `+`, `-` lines. Anything else
// inside a hunk (a stray line from a chatty git) is ignored rather than
// thrown on.

public enum UnifiedDiff {
    public static func parse(_ text: String, path: String) -> FileDiff {
        var hunks: [FileDiff.Hunk] = []
        var current: FileDiff.Hunk?
        var oldLine = 0
        var newLine = 0
        var inHunk = false

        func flush() {
            if let h = current { hunks.append(h) }
            current = nil
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.hasPrefix("@@") {
                flush()
                guard let (o, n) = parseHunkHeader(line) else { inHunk = false; continue }
                oldLine = o
                newLine = n
                current = FileDiff.Hunk(header: line, lines: [])
                inHunk = true
                continue
            }
            guard inHunk, current != nil else { continue }
            if line.hasPrefix("\\") { continue } // "\ No newline at end of file"
            if line.hasPrefix("+") {
                current?.lines.append(.init(kind: .added, oldNumber: nil, newNumber: newLine, text: String(line.dropFirst())))
                newLine += 1
            } else if line.hasPrefix("-") {
                current?.lines.append(.init(kind: .removed, oldNumber: oldLine, newNumber: nil, text: String(line.dropFirst())))
                oldLine += 1
            } else if line.hasPrefix(" ") || line.isEmpty {
                // An empty line inside a hunk is a context line whose text is
                // empty (git prints a single space, some tools trim it).
                // The trailing empty string from the final "\n" split is
                // harmless: it would add one phantom context line, so skip
                // an empty line that is the very last element.
                if line.isEmpty && rawLine.endIndex == text.endIndex { continue }
                current?.lines.append(.init(kind: .context, oldNumber: oldLine, newNumber: newLine, text: line.isEmpty ? "" : String(line.dropFirst())))
                oldLine += 1
                newLine += 1
            } else if line.hasPrefix("diff --git") {
                flush()
                inHunk = false
            }
        }
        flush()
        return FileDiff(path: path, hunks: hunks)
    }

    /// A multi-file `git diff` (one `diff --git` section per file) split into
    /// one `FileDiff` per file, keyed by its path in the new tree (the old
    /// path for a deleted file). Paths come from the `+++ b/…` / `--- a/…`
    /// lines; a section with neither (a binary file, a mode change) keys on
    /// its `diff --git` header and has no hunks.
    public static func parseAll(_ text: String) -> [String: FileDiff] {
        var out: [String: FileDiff] = [:]
        var section: [Substring] = []
        func flush() {
            guard let header = section.first, header.hasPrefix("diff --git ") else { section = []; return }
            var path: String?
            for line in section.prefix(8) {
                if line.hasPrefix("+++ b/") { path = String(line.dropFirst(6)); break }
            }
            if path == nil {
                for line in section.prefix(8) where line.hasPrefix("--- a/") { path = String(line.dropFirst(6)); break }
            }
            if path == nil, let range = header.range(of: " b/", options: .backwards) {
                path = String(header[range.upperBound...])
            }
            if let path {
                out[path] = parse(section.joined(separator: "\n"), path: path)
            }
            section = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") { flush() }
            section.append(line)
        }
        flush()
        return out
    }

    /// `@@ -12,7 +12,8 @@ func foo()` → (12, 12). `@@ -0,0 +1,5 @@` → (0, 1).
    /// A missing count means 1 (`@@ -3 +3 @@`).
    public static func parseHunkHeader(_ line: String) -> (old: Int, new: Int)? {
        let scanner = Scanner(string: line)
        scanner.charactersToBeSkipped = nil
        guard scanner.scanString("@@ -") != nil, let old = scanner.scanInt() else { return nil }
        if scanner.scanString(",") != nil { _ = scanner.scanInt() }
        guard scanner.scanString(" +") != nil, let new = scanner.scanInt() else { return nil }
        return (old, new)
    }
}

public extension FileDiff {
    /// New-side line numbers this diff touches or shows (added + context),
    /// i.e. where GitHub will accept an inline comment on the RIGHT side.
    var commentableNewLines: Set<Int> {
        var out = Set<Int>()
        for h in hunks { for l in h.lines { if let n = l.newNumber { out.insert(n) } } }
        return out
    }
}

public extension FileDiff {
    var added: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .added }.count } }
    var removed: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .removed }.count } }
    /// No added or removed line.
    var isEmpty: Bool { added == 0 && removed == 0 }

    /// Per hunk, the unchanged head lines git left out above it (nil for a
    /// hunk whose header isn't `@@ … @@`, e.g. a whole file).
    var hiddenAbove: [Int?] {
        var lastNew = 0
        return hunks.map { hunk in
            let start = hunk.header.hasPrefix("@@") ? UnifiedDiff.parseHunkHeader(hunk.header)?.new : nil
            defer { if let n = hunk.lines.last(where: { $0.newNumber != nil })?.newNumber { lastNew = n } }
            return start.map { max(0, $0 - lastNew - 1) }
        }
    }

    /// A file git doesn't track yet: one hunk, every line added.
    static func allAdded(_ text: String, path: String) -> FileDiff {
        var rows = text.components(separatedBy: "\n")
        if rows.last == "" { rows.removeLast() }
        let lines = rows.enumerated().map { Line(kind: .added, oldNumber: nil, newNumber: $0.offset + 1, text: $0.element) }
        return FileDiff(path: path, hunks: lines.isEmpty ? [] : [Hunk(header: "@@ -0,0 +1,\(lines.count) @@", lines: lines)])
    }
}

public extension FileDiff.Hunk {
    /// The declaration git names after the header's second `@@` ("" when
    /// none); a header that isn't `@@ … @@` (a whole-file hunk) as it is.
    var section: String {
        guard header.hasPrefix("@@") else { return header }
        let parts = header.components(separatedBy: "@@")
        return parts.count >= 3 ? parts[2...].joined(separator: "@@").trimmingCharacters(in: .whitespaces) : ""
    }

    /// The first new-file line the hunk covers, from its lines (nil when it
    /// only removes).
    var newStart: Int? { lines.lazy.compactMap(\.newNumber).first }
}
