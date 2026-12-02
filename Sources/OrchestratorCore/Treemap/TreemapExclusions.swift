import Foundation

/// Which files the project treemap ignores: a gitignore-flavoured exclusion
/// list kept in two markdown files that are **unioned** (a project pattern
/// adds to the global set; v1 has no negation, so "project wins" reduces to
/// union).
///
///   Global:  `<App Support>/treemap-exclusions.md`  (next to `state.json`,
///            namespace-aware) — seeded once with a commented template.
///   Project: `<projectRoot>/.orchestrator/treemap-exclusions.md` — created
///            from an empty commented template on demand.
///
/// Both are re-read on every refresh, mtime-keyed so an unchanged file costs
/// one `stat`. The file and parser shape mirror the assistant's dictation
/// vocabulary (commented markdown a human and an agent both edit), but this
/// is a separate implementation — the two share no semantics.
///
/// The matcher is a dedicated gitignore(5)-semantics matcher over UTF-8
/// bytes, precompiled per pattern list. Substring matching and `fnmatch(3)`
/// (which has no `**`) are both wrong for this; neither is used.
///
/// Supported: bare name matches any path component at any depth; `*` / `?`
/// never cross `/`; a pattern containing `/` is anchored at the project root;
/// leading `**/` = any depth; trailing `/**` = whole subtree; `a/**/b` = zero
/// or more directories; trailing `/` = directories only; a match on a
/// directory component excludes its subtree; case-sensitive.
/// NOT supported in v1: `!` negation, `[a-z]` ranges, `\` escapes.
public enum TreemapExclusions {

    // MARK: - Compiled patterns

    /// One precompiled pattern: its `/`-split segments plus the two flags
    /// that change how they are matched.
    struct Pattern: Sendable {
        /// Segments of the pattern; a `**` segment is stored verbatim.
        let segments: [[UInt8]]
        /// No `/` anywhere → matches any single path component at any depth.
        let bare: Bool
        /// Trailing `/` → only matches directory components.
        let dirOnly: Bool
    }

    /// A precompiled pattern list. Compile once per refresh, match many.
    public struct Compiled: Sendable {
        let patterns: [Pattern]
        /// True when no pattern was supplied — nothing is ever excluded.
        public var isEmpty: Bool { patterns.isEmpty }
        /// Number of compiled patterns.
        public var count: Int { patterns.count }
    }

    // MARK: - Paths

    /// `<App Support>/treemap-exclusions.md`, next to `state.json` and
    /// namespace-aware, so tests and the test bundle get their own copy.
    public static var globalPath: String {
        Persistence.stateDirectory.appendingPathComponent("treemap-exclusions.md").path
    }

    /// Where a project keeps its own additions, relative to its root.
    public static let projectRelativePath = ".orchestrator/treemap-exclusions.md"

    public static func projectPath(projectRoot: String) -> String {
        URL(fileURLWithPath: projectRoot, isDirectory: true)
            .appendingPathComponent(projectRelativePath).path
    }

    // MARK: - Templates

    /// Seeded once into `globalPath`. The active lines are the defaults every
    /// project wants; everything else is documentation.
    public static let globalTemplate = """
    # Treemap exclusions — global
    #
    # Files and folders the project treemap ignores, in every project.
    # One gitignore-style pattern per line. `#` starts a comment; blank lines
    # and fenced code blocks are ignored, so this file stays readable as
    # documentation.
    #
    # Pattern rules:
    #
    #   node_modules      a bare name matches that component at any depth
    #   *.log             `*` and `?` never cross a `/`
    #   docs/build        a pattern with a `/` is anchored at the project root
    #   **/*.min.js       a leading `**/` means "at any depth"
    #   vendor/**         a trailing `/**` excludes the whole subtree
    #   logs/             a trailing `/` matches directories only
    #
    # Matching is case-sensitive. `!` negation, `[a-z]` ranges and backslash escapes
    # are not supported.

    node_modules
    .*
    dist
    build
    .build
    """

    /// Written into a project on first "Edit Project Exclusions…". No active
    /// patterns — a project's list only ever adds to the global one.
    public static let projectTemplate = """
    # Treemap exclusions — this project
    #
    # Patterns here are added to the global list in
    # `<App Support>/treemap-exclusions.md`; they never remove from it.
    # One gitignore-style pattern per line, `#` starts a comment.
    #
    # For example:
    #
    #   generated/        a folder this project builds
    #   *.snap
    #
    # Add your patterns below.
    """

    // MARK: - Seeding

    /// Write the global template — only when the file is missing. A user's
    /// edits are never overwritten.
    @discardableResult
    public static func ensureGlobalFile() -> String {
        let path = globalPath
        if !FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.createDirectory(
                at: Persistence.stateDirectory, withIntermediateDirectories: true)
            try? globalTemplate.write(toFile: path, atomically: true, encoding: .utf8)
        }
        return path
    }

    /// Same for a project, creating `.orchestrator/` if it isn't there yet.
    @discardableResult
    public static func ensureProjectFile(projectRoot: String) -> String {
        let path = projectPath(projectRoot: projectRoot)
        if !FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.createDirectory(
                at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try? projectTemplate.write(toFile: path, atomically: true, encoding: .utf8)
        }
        return path
    }

    // MARK: - Parsing

    /// Pattern lines only: blank lines, `#` comments, markdown headings and
    /// anything inside a ``` fence are documentation.
    public static func parse(_ text: String) -> [String] {
        var patterns: [String] = []
        var inFence = false
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inFence.toggle(); continue }
            guard !inFence, !line.isEmpty, !line.hasPrefix("#") else { continue }
            patterns.append(line)
        }
        return patterns
    }

    // MARK: - Loading (mtime-keyed cache, one entry per file)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: (mtime: Date, patterns: [String])] = [:]

    /// Parsed patterns of one file; re-parsed only when its mtime changes.
    /// A missing file contributes nothing and is not an error.
    private static func loadFile(_ path: String) -> [String] {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        guard let mtime = attrs?[.modificationDate] as? Date else { return [] }
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[path], hit.mtime == mtime { return hit.patterns }
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        let patterns = parse(text)
        cache[path] = (mtime, patterns)
        return patterns
    }

    /// The union of the global patterns and, when a project is given, that
    /// project's own. Never seeds either file — `ensureGlobalFile()` /
    /// `ensureProjectFile(projectRoot:)` do that, from the UI.
    public static func load(projectRoot: String?) -> Compiled {
        var patterns = loadFile(globalPath)
        if let projectRoot {
            patterns += loadFile(projectPath(projectRoot: projectRoot))
        }
        return compile(patterns)
    }

    // MARK: - Compiling

    private static let star = UInt8(ascii: "*")
    private static let question = UInt8(ascii: "?")
    private static let slash = UInt8(ascii: "/")

    public static func compile(_ patterns: [String]) -> Compiled {
        Compiled(patterns: patterns.compactMap(compileOne))
    }

    private static func compileOne(_ pattern: String) -> Pattern? {
        var p = pattern.trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty, !p.hasPrefix("#") else { return nil }
        let dirOnly = p.hasSuffix("/")
        if dirOnly { p.removeLast() }
        // A leading `/` is accepted and means the same as no leading slash:
        // a slashed pattern is anchored at the project root either way.
        let hadLeadingSlash = p.hasPrefix("/")
        if hadLeadingSlash { p.removeFirst() }
        let segments = p.utf8.split(separator: slash).map(Array.init)
        guard !segments.isEmpty else { return nil }
        return Pattern(
            segments: segments,
            bare: segments.count == 1 && !hadLeadingSlash,
            dirOnly: dirOnly
        )
    }

    // MARK: - Matching

    /// `relativePath` is project-root-relative, `/`-separated, with no
    /// leading `./` or `/`.
    public static func isExcluded(_ relativePath: String, _ compiled: Compiled) -> Bool {
        guard !compiled.patterns.isEmpty else { return false }
        let components = Array(relativePath.utf8).split(separator: slash)
        guard !components.isEmpty else { return false }
        for pattern in compiled.patterns where matches(components, pattern) {
            return true
        }
        return false
    }

    private static func matches(_ components: [ArraySlice<UInt8>], _ pattern: Pattern) -> Bool {
        if pattern.bare {
            let seg = pattern.segments[0][...]
            // Directory-only: the final component is the file itself, so only
            // the components above it can be the directory that matched.
            let limit = pattern.dirOnly ? components.count - 1 : components.count
            for i in 0..<max(limit, 0) where segmentMatches(seg, components[i]) { return true }
            return false
        }
        // Anchored: the pattern's segments must line up from the root.
        // `dirOnly` still means the last component (the file) can't be the
        // thing that matched, so require at least one component left over.
        guard matchSegments(pattern.segments[...], components[...], dirOnly: pattern.dirOnly)
        else { return false }
        return true
    }

    /// Segment-wise match. When the pattern runs out with path components
    /// left over it is still a match: the pattern named a directory, and a
    /// directory match excludes its whole subtree.
    private static func matchSegments(
        _ pattern: ArraySlice<[UInt8]>,
        _ path: ArraySlice<ArraySlice<UInt8>>,
        dirOnly: Bool
    ) -> Bool {
        var pattern = pattern, path = path
        while let head = pattern.first {
            if head.count == 2, head[0] == star, head[1] == star {
                pattern = pattern.dropFirst()
                // Trailing `**` swallows the rest of the subtree, but it has
                // to actually have one: `vendor/**` needs a component under
                // `vendor`.
                if pattern.isEmpty { return !path.isEmpty }
                var rest = path
                while true {
                    if matchSegments(pattern, rest, dirOnly: dirOnly) { return true }
                    if rest.isEmpty { return false }
                    rest = rest.dropFirst()
                }
            }
            guard let segment = path.first, segmentMatches(head[...], segment) else { return false }
            pattern = pattern.dropFirst()
            path = path.dropFirst()
        }
        // Pattern consumed. Directory-only patterns need something below the
        // match to prove the matched component was a directory.
        return dirOnly ? !path.isEmpty : true
    }

    /// Classic `*` / `?` glob with backtracking, within one segment — neither
    /// wildcard can cross a `/` because it never sees one.
    private static func segmentMatches(_ pattern: ArraySlice<UInt8>, _ segment: ArraySlice<UInt8>) -> Bool {
        var pi = pattern.startIndex, si = segment.startIndex
        var starAt = -1, resumeAt = segment.startIndex
        while si < segment.endIndex {
            if pi < pattern.endIndex, pattern[pi] == question || pattern[pi] == segment[si] {
                pi += 1; si += 1
            } else if pi < pattern.endIndex, pattern[pi] == star {
                starAt = pi; resumeAt = si; pi += 1
            } else if starAt >= 0 {
                pi = starAt + 1; resumeAt += 1; si = resumeAt
            } else {
                return false
            }
        }
        while pi < pattern.endIndex, pattern[pi] == star { pi += 1 }
        return pi == pattern.endIndex
    }
}
