import Foundation

/// A Bash command read as text: its pipeline / `&&` / `;` segments, each split into words
/// with the quotes removed. No shell is run and nothing is expanded: `$VAR`, `~`, `*` and
/// `$(…)` stay as written (the inside of `$(…)` and of backticks is read as its own segment).
/// A heredoc's body (`<<WORD`, `<<-WORD`, `<<'WORD'`, `<<"WORD"`: the lines up to the one that
/// is exactly WORD) is text, not commands: it gives no segment and no word. A here-string
/// (`<<<`) is an ordinary word.
struct ShellCommand {
    struct Segment: Equatable {
        /// The segment as written, trimmed.
        var text: String
        /// Its words, redirect targets left out.
        var words: [String]
        /// The words after `>` / `>>` (and `2>`, `&>`).
        var redirects: [String]
    }

    static func segments(of command: String) -> [Segment] {
        var segments: [Segment] = []
        var words: [String] = [], redirects: [String] = []
        var word = "", hasWord = false
        var nextIsRedirect = false
        var segmentStart = command.startIndex
        var index = command.startIndex
        /// Heredocs opened on the current line; their bodies start after its line break.
        var heredocs: [(delimiter: String, stripTabs: Bool)] = []
        let end = command.endIndex

        func endWord() {
            guard hasWord else { return }
            if nextIsRedirect { redirects.append(word) } else { words.append(word) }
            nextIsRedirect = false
            word = ""
            hasWord = false
        }
        func endSegment(at end: String.Index, next: String.Index) {
            endWord()
            if !words.isEmpty || !redirects.isEmpty {
                let text = command[segmentStart..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                segments.append(Segment(text: text, words: words, redirects: redirects))
            }
            words = []
            redirects = []
            nextIsRedirect = false
            segmentStart = next
        }
        func peek(_ i: String.Index) -> Character? {
            let next = command.index(after: i)
            return next < command.endIndex ? command[next] : nil
        }

        while index < command.endIndex {
            let c = command[index]
            var next = command.index(after: index)
            switch c {
            case "'":
                // Everything to the closing quote is literal; an unclosed one runs to the end.
                hasWord = true
                while next < command.endIndex, command[next] != "'" {
                    word.append(command[next])
                    next = command.index(after: next)
                }
                if next < command.endIndex { next = command.index(after: next) }
            case "\"":
                hasWord = true
                while next < command.endIndex, command[next] != "\"" {
                    if command[next] == "\\", let escaped = peek(next), "\"\\$`".contains(escaped) {
                        word.append(escaped)
                        next = command.index(next, offsetBy: 2)
                    } else {
                        word.append(command[next])
                        next = command.index(after: next)
                    }
                }
                if next < command.endIndex { next = command.index(after: next) }
            case "\\":
                if next < command.endIndex {
                    // A backslash before a line break joins the lines.
                    if command[next] != "\n" { word.append(command[next]); hasWord = true }
                    next = command.index(after: next)
                }
            case " ", "\t":
                endWord()
            case "#" where !hasWord:
                // A comment runs to the end of the line.
                while next < command.endIndex, command[next] != "\n" { next = command.index(after: next) }
            case ">":
                endWord()
                while next < command.endIndex, ">&|".contains(command[next]) { next = command.index(after: next) }
                nextIsRedirect = true
            case "<":
                endWord()
                var count = 1
                while next < end, command[next] == "<" {
                    count += 1
                    next = command.index(after: next)
                }
                guard count == 2 else { break }
                // A heredoc: read its delimiter (quotes removed), which is not a word of the command.
                var stripTabs = false
                if next < end, command[next] == "-" {
                    stripTabs = true
                    next = command.index(after: next)
                }
                while next < end, command[next] == " " || command[next] == "\t" { next = command.index(after: next) }
                var delimiter = ""
                while next < end {
                    let d = command[next]
                    if d == "'" || d == "\"" {
                        var close = command.index(after: next)
                        while close < end, command[close] != d {
                            delimiter.append(command[close])
                            close = command.index(after: close)
                        }
                        next = close < end ? command.index(after: close) : close
                    } else if d == "\\" {
                        let escaped = command.index(after: next)
                        if escaped < end { delimiter.append(command[escaped]) }
                        next = escaped < end ? command.index(after: escaped) : escaped
                    } else if " \t\n;|&()<>".contains(d) {
                        break
                    } else {
                        delimiter.append(d)
                        next = command.index(after: next)
                    }
                }
                if !delimiter.isEmpty { heredocs.append((delimiter, stripTabs)) }
            case "\n" where !heredocs.isEmpty:
                // The bodies follow, in the order the heredocs were opened; one that never
                // ends takes the rest of the command.
                var cursor = next
                for heredoc in heredocs {
                    var closed = false
                    while cursor < end, !closed {
                        let lineEnd = command[cursor...].firstIndex(of: "\n") ?? end
                        var line = command[cursor..<lineEnd]
                        if heredoc.stripTabs { line = line.drop(while: { $0 == "\t" }) }
                        cursor = lineEnd < end ? command.index(after: lineEnd) : end
                        closed = String(line) == heredoc.delimiter
                    }
                    if !closed { cursor = end }
                }
                heredocs = []
                next = cursor
                endSegment(at: index, next: next)
            case "&" where peek(index) == ">":
                // `&>`: the `>` is read next.
                endWord()
            case "\n", ";", "|", "&", "(", ")", "`":
                while next < command.endIndex, "|&;".contains(command[next]), "|&;".contains(c) { next = command.index(after: next) }
                endSegment(at: index, next: next)
            default:
                word.append(c)
                hasWord = true
            }
            index = next
        }
        endSegment(at: command.endIndex, next: command.endIndex)
        return segments
    }
}

extension KnowledgeUsageClassifier.Resolver {
    private static let opens: Set<String> = ["cat", "head", "tail", "less", "more", "bat", "nl", "wc", "sed", "awk", "open"]
    private static let searches: Set<String> = ["rg", "grep", "ag", "ack", "find", "fd", "ls", "tree"]
    private static let writes: Set<String> = ["tee", "mv", "cp", "touch", "rm"]
    /// Words before the command itself.
    static let prefixes: Set<String> = ["sudo", "command", "env", "time", "nohup", "exec", "builtin", "xargs"]

    /// What a Bash command did in the knowledge folder (source `.shell`); `.other` when nothing.
    /// Never a code edit. A `cd` segment moves the folder the later segments' relative paths
    /// are resolved against (as text; a `cd` in a subshell or pipeline is followed too).
    func shell(_ command: String, cwd: String?, folders: Folders) -> KnowledgeUsageClassifier.Outcome {
        typealias Classified = KnowledgeUsageClassifier.Classified
        var out: [Classified] = []
        var cwd = cwd.flatMap { $0.hasPrefix("/") ? Self.lexical($0) : nil }

        func knowledgePath(_ word: String) -> KnowledgeUsageClassifier.KnowledgePath? {
            guard let absolute = Self.absolute(word, cwd: cwd), case .knowledge(let path) = place(absolute, in: folders) else { return nil }
            return path
        }

        for segment in ShellCommand.segments(of: command) {
            var words = segment.words[...]
            while let first = words.first, Self.prefixes.contains(first) || Self.isAssignment(first) { words = words.dropFirst() }
            let name = words.first.map { String($0.split(separator: "/").last ?? "") } ?? ""
            let arguments = words.dropFirst()

            if name == "cd" {
                if let target = arguments.first(where: { !$0.hasPrefix("-") }), let moved = Self.absolute(target, cwd: cwd) {
                    cwd = Self.lexical(moved)
                }
                continue
            }

            var documents: [String] = [], named = false, globbed = false
            for word in arguments where !word.hasPrefix("-") {
                guard let path = knowledgePath(word) else { continue }
                named = true
                switch path {
                case .document(let slug): if !documents.contains(slug) { documents.append(slug) }
                case .folder: if word.contains(where: { "*?[".contains($0) }) { globbed = true }
                }
            }
            var written: [String] = []
            for word in segment.redirects {
                if case .document(let slug) = knowledgePath(word), !written.contains(slug) { written.append(slug) }
            }

            let query = Self.capped(segment.text)
            if Self.searches.contains(name) {
                if named { out.append(Classified(kind: .search, source: .shell, query: query)) }
            } else if Self.writes.contains(name) || (name == "sed" && arguments.contains(where: Self.isInPlace)) {
                for slug in documents where !written.contains(slug) { written.append(slug) }
            } else if !documents.isEmpty {
                out += documents.map { Classified(kind: .open, source: .shell, slug: $0) }
            } else if globbed, Self.opens.contains(name) {
                // `cat knowledge/*.md`: which documents is not known without expanding, so it
                // is a look through the folder.
                out.append(Classified(kind: .search, source: .shell, query: query))
            }
            out += written.map { Classified(kind: .write, source: .shell, slug: $0) }
        }
        return out.isEmpty ? .other : .events(out)
    }

    /// A word as an absolute path: itself, or under `cwd`. Nil for `~…` and for a relative
    /// word with no `cwd`.
    static func absolute(_ word: String, cwd: String?) -> String? {
        if word.hasPrefix("/") { return word }
        guard let cwd, !word.isEmpty, !word.hasPrefix("~") else { return nil }
        return cwd == "/" ? "/" + word : cwd + "/" + word
    }

    /// `NAME=value` before a command.
    static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals != word.startIndex else { return false }
        return word[..<equals].allSatisfy { $0 == "_" || $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// sed's edit-in-place flag: `-i`, `-i.bak`, `-Ei`, `--in-place`.
    private static func isInPlace(_ word: String) -> Bool {
        if word.hasPrefix("--") { return word.hasPrefix("--in-place") }
        return word.hasPrefix("-") && word.contains("i") && !word.contains("/")
    }
}
