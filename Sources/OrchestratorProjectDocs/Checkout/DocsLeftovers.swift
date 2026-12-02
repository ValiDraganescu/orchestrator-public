import Foundation

/// What a migration left behind in the code: tracked files that still point at
/// the legacy docs folder. Report only: nothing here edits the project.
public struct DocsLeftovers: Equatable, Sendable {
    /// A tracked file that mentions `<legacy>/features/`, `<legacy>/knowledge/` or `<legacy>/issues/`.
    public struct Mention: Equatable, Sendable {
        public var path: String
        /// The lines that mention it (all of them).
        public var lines: [Int]
        /// The lines where the mention is inside a string handed to a file-reading
        /// call or an import. A guess from the line's text, not a parse.
        public var readingLines: [Int]

        public var readsFile: Bool { !readingLines.isEmpty }
    }

    public struct Skill: Equatable, Sendable {
        /// `.claude/skills/supervisor`, relative to the main checkout.
        public var path: String
        /// How many files git tracks under it (0: the folder is there but untracked).
        public var trackedFiles: Int
    }

    public var legacyFolder: String
    /// What was read: "the working tree" (the main checkout is on the default
    /// branch, so uncommitted cleanup counts) or the default branch's name.
    public var scanned: String
    /// Files that read a docs file first, then the rest by path.
    public var mentions: [Mention]
    /// Files that import the old index: `@<legacy>/knowledge/INDEX.md` (`CLAUDE.md`).
    public var imports: [String]
    /// The project-local `supervisor` skill the bundled `orc-supervisor` replaces.
    public var supervisorSkill: Skill?
    /// Files outside that skill that name it (a gate script that runs its app).
    public var skillMentions: [Mention]

    public var readers: [Mention] { mentions.filter(\.readsFile) }
    public var isEmpty: Bool { mentions.isEmpty && imports.isEmpty && supervisorSkill == nil && skillMentions.isEmpty }

    public static let supervisorSkillPath = ".claude/skills/supervisor"
    /// Said wherever `readsFile` is shown.
    public static let readsFileCaveat = "\"reads a file\" is a guess from the line's text (a quoted path next to an import or a read call), not a parse"
}

/// `DocsCheckout.wasMigrated`'s answers, by main checkout path. `migrate` sets it.
enum DocsMigratedMemo {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: Bool] = [:]

    static func value(_ mainCheckout: URL) -> Bool? {
        lock.lock(); defer { lock.unlock() }
        return known[mainCheckout.standardizedFileURL.path]
    }

    static func set(_ migrated: Bool, _ mainCheckout: URL) {
        lock.lock(); defer { lock.unlock() }
        known[mainCheckout.standardizedFileURL.path] = migrated
    }
}

extension DocsCheckout {
    /// The subject `migrate` gives its commit on the default branch.
    static func removalSubject(legacyFolder: String) -> String {
        "docs: move \(legacyFolder)/ to the \(ProjectDocs.branch) branch"
    }

    /// Whether the default branch carries `migrate`'s removal commit: the
    /// project's docs were moved off it by the app. Walks the branch's log, so
    /// the answer is remembered per checkout for the run of the app.
    public func wasMigrated(mainCheckout: URL, legacyFolder: String = DocsSettings.legacyFolder,
                            defaultBranch: String? = nil) async -> Bool {
        if let known = DocsMigratedMemo.value(mainCheckout) { return known }
        guard let legacy = DocsSettings.normalizedFolder(legacyFolder) else { return false }
        let branch: String
        if let defaultBranch { branch = defaultBranch } else { branch = await self.defaultBranch(mainCheckout: mainCheckout) }
        let found = await git.run(["log", "-1", "--format=%H", "--fixed-strings",
                                   "--grep=\(DocsCheckout.removalSubject(legacyFolder: legacy))", branch, "--"],
                                  in: mainCheckout, timeout: 120, probe: true)
        let migrated = found.ok && !found.trimmed.isEmpty
        if found.ok { DocsMigratedMemo.set(migrated, mainCheckout) }
        return migrated
    }

    /// Tracked files that still point at the legacy docs folder. Reads the
    /// main checkout's working tree when it is on the default branch (so a
    /// cleanup under way counts before it is committed), else the default
    /// branch itself. Two `git grep` calls and an `ls-files`; writes nothing.
    public func leftovers(mainCheckout: URL, legacyFolder: String = DocsSettings.legacyFolder,
                          folder: String = DocsSettings.defaultFolder,
                          defaultBranch: String? = nil) async -> DocsLeftovers {
        let legacy = DocsSettings.normalizedFolder(legacyFolder) ?? DocsSettings.legacyFolder
        let branch: String
        if let defaultBranch { branch = defaultBranch } else { branch = await self.defaultBranch(mainCheckout: mainCheckout) }
        let onDefault = await currentBranch(mainCheckout) == branch
        let tree: [String] = onDefault ? [] : [branch]
        let skill = DocsLeftovers.supervisorSkillPath
        // Not the legacy folder itself (a branch that still has it), not the docs folder.
        let outside = ["--", ".", ":(exclude)\(legacy)", ":(exclude)\(DocsSettings.normalizedFolder(folder) ?? folder)"]

        let needles = ["features", "knowledge", "issues"].map { "\(legacy)/\($0)/" }
        let docsHits = await grep(needles, tree: tree, pathspec: outside + [":(exclude)\(skill)"], in: mainCheckout)
        let skillHits = await grep([skill], tree: tree, pathspec: outside + [":(exclude)\(skill)"], in: mainCheckout)

        let importLine = "@\(legacy)/knowledge/INDEX.md"
        var imports: [String] = []
        var mentions: [DocsLeftovers.Mention] = []
        for (path, lines) in docsHits {
            var mention = DocsLeftovers.Mention(path: path, lines: [], readingLines: [])
            for (number, text) in lines {
                if text.trimmingCharacters(in: .whitespaces) == importLine {
                    if !imports.contains(path) { imports.append(path) }
                    continue
                }
                guard !DocsCheckout.occurrences(of: needles, in: text).isEmpty else { continue }
                mention.lines.append(number)
                if DocsCheckout.readsFile(text, path: path, needles: needles) { mention.readingLines.append(number) }
            }
            if !mention.lines.isEmpty { mentions.append(mention) }
        }
        mentions.sort { ($0.readsFile ? 0 : 1, $0.path) < ($1.readsFile ? 0 : 1, $1.path) }

        var found: DocsLeftovers.Skill?
        let tracked = await git.run(["ls-tree", "-r", "--name-only", "-z", onDefault ? "HEAD" : branch, "--", skill + "/"],
                                    in: mainCheckout, probe: true)
        var count = tracked.ok ? tracked.nulSeparated.count : 0
        if onDefault {
            // What the index still has: a `git rm` not committed yet counts as gone.
            let indexed = await git.run(["ls-files", "-z", "--", skill + "/"], in: mainCheckout, probe: true)
            if indexed.ok { count = indexed.nulSeparated.count }
        }
        let onDisk = onDefault && DocsCheckout.holdsFiles(mainCheckout.appendingPathComponent(skill, isDirectory: true))
        if count > 0 || onDisk { found = .init(path: skill, trackedFiles: count) }

        return DocsLeftovers(
            legacyFolder: legacy, scanned: onDefault ? "the working tree" : branch,
            mentions: mentions, imports: imports.sorted(), supervisorSkill: found,
            skillMentions: skillHits.map { .init(path: $0.path, lines: $0.lines.map(\.0), readingLines: []) })
    }

    /// `git grep` for fixed strings over tracked text files: path → (line number, text), paths in git's order.
    private func grep(_ needles: [String], tree: [String], pathspec: [String],
                      in mainCheckout: URL) async -> [(path: String, lines: [(Int, String)])] {
        var args = ["grep", "-n", "-I", "-z", "--fixed-strings", "--no-color"]
        for needle in needles { args += ["-e", needle] }
        // Exit 1 is "no match".
        let output = await git.run(args + tree + pathspec, in: mainCheckout, timeout: 120, probe: true)
        var order: [String] = []
        var byPath: [String: [(Int, String)]] = [:]
        // `-z`: `<tree>:<path>\0<line>\0<text>\n`.
        for record in output.stdout.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = record.split(separator: "\0", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3, let number = Int(fields[1]) else { continue }
            var path = String(fields[0])
            if let name = tree.first, path.hasPrefix(name + ":") { path = String(path.dropFirst(name.count + 1)) }
            if byPath[path] == nil { order.append(path) }
            byPath[path, default: []].append((number, String(fields[2])))
        }
        return order.map { (path: $0, lines: byPath[$0] ?? []) }
    }

    private static let prose: Set<String> = ["md", "mdx", "markdown", "txt", "rst", "adoc", "html", "htm"]
    private static let readCall = Rx(#"(\b(readFileSync|readFile|readdirSync|readdir|createReadStream|existsSync|statSync|accessSync|require|import|fopen|open|read_text|read_to_string|include_str|include_bytes|contentsOf|contentsOfFile|URL|glob|globSync)\s*\()|(\bcontentsOf(File)?\s*:)|(^\s*(import|export)\b)|(\bfrom\s+['"`])|(^\s*(source|\.|cat|cp|rsync|node|python3?|deno|bun)\s)|(\s(<|cat|cp|node)\s)"#)

    /// Best effort: the mention sits inside a quoted string (or is an argument of
    /// a shell command) on a line that also has an import or a file-reading call.
    /// Prose files and comment lines never count.
    static func readsFile(_ line: String, path: String, needles: [String]) -> Bool {
        if prose.contains((path as NSString).pathExtension.lowercased()) { return false }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for comment in ["//", "*", "/*", "#", "--", "<!--"] where trimmed.hasPrefix(comment) { return false }
        guard readCall.test(line) else { return false }
        let shell = ["sh", "bash", "zsh", "yml", "yaml", ""].contains((path as NSString).pathExtension.lowercased())
        for hit in occurrences(of: needles, in: line) {
            let before = line[line.startIndex..<hit]
            // An odd number of one quote character before it: inside a string.
            let quoted = ["\"", "'", "`"].contains { quote in
                before.filter { String($0) == quote }.count % 2 == 1
            }
            if quoted || shell { return true }
        }
        return false
    }

    /// Where the line names the legacy folder: `docs/features/`, not the tail of another
    /// folder's name (`project-docs/features/`, `mydocs/knowledge/`).
    static func occurrences(of needles: [String], in line: String) -> [String.Index] {
        var hits: [String.Index] = []
        for needle in needles {
            var search = line.startIndex..<line.endIndex
            while let hit = line.range(of: needle, range: search) {
                search = hit.upperBound..<line.endIndex
                if hit.lowerBound > line.startIndex {
                    let previous = line[line.index(before: hit.lowerBound)]
                    if previous.isLetter || previous.isNumber || previous == "-" || previous == "_" { continue }
                }
                hits.append(hit.lowerBound)
            }
        }
        return hits
    }
}
