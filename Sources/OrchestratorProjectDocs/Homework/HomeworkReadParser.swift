import Foundation

/// What one tool call of an agent read, by the rules of D5 in
/// `features/homework-check/decisions.md`: the files (real paths, as `realpath` gives them) and
/// the knowledge documents (slugs). Asks the file system (`realpath`, `stat`): call off main.
///
/// - A file tool counts for its file: `Read` (any range), `Edit`, `Write`, `MultiEdit`,
///   `NotebookEdit`, and `Grep` given a file (not a folder). `Glob` never.
/// - A Bash command counts for the files a reading command names (`cat`, `head`, `tail`,
///   `sed`, `less`, `more`, `bat`, `nl`, `awk`, `jq`, `rg`, `grep`), read as text by the
///   analytics shell parser (`ShellCommand`): no shell, no expansion, a `cd` segment moves the
///   folder later words resolve against. A word counts only when it is an existing regular
///   file, so a folder search (`rg foo Sources/`), a pattern or a flag's value is never one.
/// - A file in the docs folder's `knowledge/` also counts as that document.
enum HomeworkReadParser {
    struct Found: Equatable {
        var files: [String] = []
        var knowledge: [String] = []
    }

    private static let fileTools: Set<String> = ["Read", "Edit", "Write", "MultiEdit", "NotebookEdit"]
    /// The reading commands, with what their flags mean.
    private struct Reader {
        /// The first operand is a script or a pattern, not a file, unless a `script` flag gave it.
        var scripted = false
        /// Flags that give the script or pattern, so every operand is a file.
        var script: Set<String> = []
        /// Flags whose value is the next word. Only the common ones: a stray word is dropped
        /// anyway unless it names an existing file.
        var value: Set<String> = []
        /// Flags followed by two words (jq's `--arg name value`).
        var pair: Set<String> = []
    }

    private static let search = Reader(
        scripted: true, script: ["-e", "-f", "--regexp", "--file"],
        value: ["-A", "-B", "-C", "-m", "-g", "-t", "-T", "-M", "--glob", "--type", "--type-not", "--max-count",
                "--context", "--before-context", "--after-context"])
    private static let readers: [String: Reader] = [
        "cat": Reader(), "less": Reader(), "more": Reader(), "nl": Reader(),
        "head": Reader(value: ["-n", "-c"]), "tail": Reader(value: ["-n", "-c"]),
        "bat": Reader(value: ["-l", "-r", "-H", "--language", "--line-range", "--highlight-line"]),
        "sed": Reader(scripted: true, script: ["-e", "-f", "--expression", "--file"]),
        "awk": Reader(scripted: true, script: ["-f"], value: ["-F", "-v"]),
        "jq": Reader(scripted: true, script: ["-f", "--from-file"], value: ["--indent"],
                     pair: ["--arg", "--argjson", "--slurpfile", "--rawfile"]),
        "rg": search, "grep": search,
    ]

    static func reads(_ use: AgentToolUse, docs: URL?) -> Found {
        var found = Found()
        let cwd = use.cwd.flatMap { $0.hasPrefix("/") ? KnowledgeUsageClassifier.Resolver.lexical($0) : nil }
        switch use.toolName {
        case _ where fileTools.contains(use.toolName):
            guard let path = use.filePath, let absolute = absolute(path, cwd: cwd) else { break }
            found.files.append(KnowledgeUsageClassifier.Resolver.realPath(absolute))
        case "Grep":
            guard let path = use.filePath, let absolute = absolute(path, cwd: cwd) else { break }
            let real = KnowledgeUsageClassifier.Resolver.realPath(absolute)
            if isRegularFile(real) { found.files.append(real) }
        case "Bash":
            guard let command = use.command else { break }
            found.files = shell(command, cwd: cwd)
        default:
            break
        }
        if let docs, !found.files.isEmpty {
            let resolver = KnowledgeUsageClassifier.Resolver.shared
            let folders = resolver.folders(for: docs)
            for file in found.files {
                if case .knowledge(.document(let slug)) = resolver.place(file, in: folders), !found.knowledge.contains(slug) {
                    found.knowledge.append(slug)
                }
            }
        }
        return found
    }

    /// The existing regular files the reading commands of `command` name, real paths.
    static func shell(_ command: String, cwd start: String?) -> [String] {
        typealias Resolver = KnowledgeUsageClassifier.Resolver
        var cwd = start
        var out: [String] = []
        for segment in ShellCommand.segments(of: command) {
            var words = segment.words[...]
            while let first = words.first, Resolver.prefixes.contains(first) || Resolver.isAssignment(first) { words = words.dropFirst() }
            let name = words.first.map { String($0.split(separator: "/").last ?? "") } ?? ""
            let arguments = Array(words.dropFirst())

            if name == "cd" {
                if let target = arguments.first(where: { !$0.hasPrefix("-") }), let moved = absolute(target, cwd: cwd) {
                    cwd = moved
                }
                continue
            }
            guard let reader = readers[name] else { continue }

            var operands: [String] = []
            var scriptGiven = false
            var index = 0
            while index < arguments.count {
                let word = arguments[index]
                index += 1
                if word == "--" {
                    operands += arguments[index...]
                    break
                }
                guard word.hasPrefix("-"), word != "-" else {
                    operands.append(word)
                    continue
                }
                if reader.script.contains(word) {
                    scriptGiven = true
                    index += 1
                } else if reader.value.contains(word) {
                    index += 1
                } else if reader.pair.contains(word) {
                    index += 2
                }
            }
            if reader.scripted, !scriptGiven, !operands.isEmpty { operands.removeFirst() }

            for word in operands {
                // `$VAR`, globs and `$(…)` are not expanded: they name nothing.
                guard !word.contains(where: { "$*?[`".contains($0) }), let path = absolute(word, cwd: cwd) else { continue }
                let real = Resolver.realPath(path)
                if !out.contains(real), isRegularFile(real) { out.append(real) }
            }
        }
        return out
    }

    /// A word as an absolute path, `.` and `..` removed: itself, `~/…` under the home folder,
    /// or under `cwd`. Nil for a relative word with no `cwd`.
    private static func absolute(_ word: String, cwd: String?) -> String? {
        let path: String?
        if word == "~" || word.hasPrefix("~/") {
            path = NSHomeDirectory() + word.dropFirst()
        } else {
            path = KnowledgeUsageClassifier.Resolver.absolute(word, cwd: cwd)
        }
        return path.map(KnowledgeUsageClassifier.Resolver.lexical)
    }

    private static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }
}
