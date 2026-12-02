import Foundation

/// "What does this text talk about?": the files of a checkout and the knowledge documents a
/// text (an agent's turn, the user's message) mentions, by the rules of D8 in
/// `features/homework-check/decisions.md`. Precision first: a wrong match costs the agent a turn.
public enum HomeworkMentions {
    /// At most this many names are taken from one text (the rest is not read).
    public static let candidateLimit = 200
    /// A name that points at more files than this is too common to point anywhere.
    public static let maxFiles = 3
    /// The call answers with what it has after this long.
    public static let budget: TimeInterval = 0.3

    /// Runs `git grep`: call off main. Never opens a path of the text; paths are only compared
    /// with `files`. `excluding` are files the caller does not want named (the ones the agent
    /// created in this session), relative to the checkout or absolute.
    public static func find(
        in text: String,
        files: HomeworkFiles,
        knowledge: [KnowledgeDocument],
        excluding: Set<String> = [],
        budget: TimeInterval = budget
    ) async -> HomeworkMentionResult {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, budget) * 1e9)
        var scanner = MentionScanner(limit: candidateLimit)
        scanner.scan(text, deadline: deadline)
        var cutShort = scanner.cutShort
        let candidates = scanner.candidates

        let excluded = Set(excluding.map { $0.hasPrefix("/") ? (files.relative($0) ?? $0) : stripDotSlash($0) })
        let slugs = Set(knowledge.map(\.slug))
        var found = Found()
        var toGrep: [(name: String, order: Int)] = []

        for (order, candidate) in candidates.enumerated() {
            switch candidate.kind {
            case .path:
                if let slug = knowledgeSlug(candidate.text), slugs.contains(slug) {
                    found.knowledge(slug, .knowledgeName, candidate.text, score: 1_000)
                    continue
                }
                for path in pathTargets(candidate.text, files) { found.file(path, .path, candidate.text, order) }
            case .fileName:
                if let slug = knowledgeSlug(candidate.text), slugs.contains(slug) {
                    found.knowledge(slug, .knowledgeName, candidate.text, score: 1_000)
                }
                for path in few(files.byName[candidate.text]) { found.file(path, .fileName, candidate.text, order) }
            case .codeName:
                if let paths = files.byBase[candidate.text] {
                    for path in few(paths) { found.file(path, .baseName, candidate.text, order) }
                } else {
                    toGrep.append((candidate.text, order))
                }
            }
        }

        let grep = await DeclarationGrep.declarations(of: toGrep.map(\.name), root: files.root, deadline: deadline)
        cutShort = cutShort || grep.cutShort
        for (name, order) in toGrep {
            guard let declared = grep.declaredIn[name] else { continue }
            let listed = declared.filter(files.contains)
            for path in few(listed.sorted()) { found.file(path, .declaration, name, order) }
        }

        if !knowledge.isEmpty {
            let prepared = HomeworkKnowledgeMatch.prepare(knowledge)
            let names = candidates.map { $0.kind == .path ? String($0.text.split(separator: "/").last ?? "") : $0.text }
            let lowered = Array(text.utf8).map(Byte.lower)
            let matched = lowered.withUnsafeBufferPointer {
                HomeworkKnowledgeMatch.match(prepared, lowered: $0, textNames: names, deadline: deadline)
            }
            cutShort = cutShort || matched.cutShort
            for (mention, score) in matched.mentions {
                guard case .knowledge(let slug) = mention.target else { continue }
                for word in mention.words { found.knowledge(slug, mention.kind, word, score: 0) }
                found.knowledgeScore[slug, default: 0] += score
            }
        }

        return HomeworkMentionResult(mentions: found.ranked(excluding: excluded), cutShort: cutShort, grepRuns: grep.runs)
    }

    /// The paths a name points at, when there are one to `maxFiles` of them; none when more.
    private static func few(_ paths: [String]?) -> [String] {
        guard let paths, paths.count <= maxFiles else { return [] }
        return paths
    }

    /// The files a path of the text names: the file itself when it is in the list (absolute
    /// under the checkout, or relative to it); else the listed files the path ends with, or
    /// that end with it, sharing at least a folder and the name (`OrchestratorCore/Worktrees.swift`,
    /// `/elsewhere/orchestrator/Sources/X.swift`), when there are one to three.
    static func pathTargets(_ raw: String, _ files: HomeworkFiles) -> [String] {
        guard !raw.hasPrefix("~") else { return [] }
        let text = stripDotSlash(raw)
        let relative = text.hasPrefix("/") ? files.relative(text) : text
        if let relative, files.contains(relative) { return [relative] }
        guard let name = text.split(separator: "/").last, let named = files.byName[String(name)] else { return [] }
        let tail = text.hasPrefix("/") ? nil : text
        let hits = named.filter { path in
            (path.contains("/") && text.hasSuffix("/" + path)) || (tail.map { $0.contains("/") && path.hasSuffix("/" + $0) } ?? false)
        }
        return hits.count <= maxFiles ? hits : []
    }

    /// `…/knowledge/<slug>.md` → `slug`.
    static func knowledgeSlug(_ path: String) -> String? {
        let parts = path.split(separator: "/")
        guard let last = parts.last, last.hasSuffix(".md"), parts.count >= 2, parts[parts.count - 2] == "knowledge" else { return nil }
        return String(last.dropLast(3))
    }

    static func stripDotSlash(_ path: String) -> String {
        var path = Substring(path)
        while path.hasPrefix("./") { path = path.dropFirst(2) }
        return String(path)
    }

    /// The mentions gathered, each target once with its strongest kind and every word that named it.
    private struct Found {
        struct Entry {
            var kind: HomeworkMention.Kind
            var words: [String]
            var order: Int
        }

        var files: [String: Entry] = [:]
        var knowledgeEntries: [String: Entry] = [:]
        var knowledgeScore: [String: Int] = [:]

        mutating func file(_ path: String, _ kind: HomeworkMention.Kind, _ word: String, _ order: Int) {
            if var entry = files[path] {
                entry.kind = min(entry.kind, kind)
                entry.order = min(entry.order, order)
                if !entry.words.contains(word) { entry.words.append(word) }
                files[path] = entry
            } else {
                files[path] = Entry(kind: kind, words: [word], order: order)
            }
        }

        mutating func knowledge(_ slug: String, _ kind: HomeworkMention.Kind, _ word: String, score: Int) {
            knowledgeScore[slug, default: 0] += score
            if var entry = knowledgeEntries[slug] {
                entry.kind = min(entry.kind, kind)
                if !entry.words.contains(word) { entry.words.append(word) }
                knowledgeEntries[slug] = entry
            } else {
                knowledgeEntries[slug] = Entry(kind: kind, words: [word], order: knowledgeEntries.count)
            }
        }

        func ranked(excluding excluded: Set<String>) -> [HomeworkMention] {
            let fileRows = files.filter { !excluded.contains($0.key) }.sorted { a, b in
                (a.value.kind, a.value.order, a.key) < (b.value.kind, b.value.order, b.key)
            }
            let knowledgeRows = knowledgeEntries.sorted { a, b in
                let sa = knowledgeScore[a.key] ?? 0, sb = knowledgeScore[b.key] ?? 0
                return sa != sb ? sa > sb : (a.value.kind, a.key) < (b.value.kind, b.key)
            }
            return fileRows.map { HomeworkMention(target: .file($0.key), kind: $0.value.kind, words: $0.value.words) }
                + knowledgeRows.map { HomeworkMention(target: .knowledge($0.key), kind: $0.value.kind, words: $0.value.words) }
        }
    }
}
