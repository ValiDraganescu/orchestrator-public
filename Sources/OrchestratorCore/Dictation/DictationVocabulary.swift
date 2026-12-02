import Foundation

/// User-maintained dictation vocabulary (superwhisper's "replacements" +
/// "vocabulary" in one file): names, jargon and phrases the recogniser
/// keeps mishearing — a non-native accent makes this a daily papercut.
///
/// File: `<assistant home>/dictation-vocabulary.md` — inside the assistant's
/// home so it shows in the Assistant → Files explorer and the assistant
/// itself can edit it on request ("add 'Coolify' to my dictation words").
///
/// Format (one entry per line, `#` comments; markdown headings and fenced
/// code blocks are documentation, never entries):
///   heard phrase => intended text     exact replacement, case-insensitive,
///                                     applied deterministically to every
///                                     transcript (no model involved)
///   Some Term                         vocabulary hint: handed to the
///                                     optional on-device model pass as a
///                                     word the speaker uses
public enum DictationVocabulary {
    public struct Entry: Equatable {
        public let heard: String
        public let meant: String
        public init(heard: String, meant: String) {
            self.heard = heard
            self.meant = meant
        }
    }

    public struct Snapshot: Equatable {
        public var replacements: [Entry] = []
        public var terms: [String] = []
        public var isEmpty: Bool { replacements.isEmpty && terms.isEmpty }
        public init(replacements: [Entry] = [], terms: [String] = []) {
            self.replacements = replacements
            self.terms = terms
        }
    }

    /// Global file — words that hold everywhere (names, your own jargon).
    public static var path: String { AssistantHome.path() + "/dictation-vocabulary.md" }

    /// Per-project file — words that only make sense inside one project
    /// ("an advisor => NetVisor" must not fire while dictating elsewhere).
    /// Merged OVER the global file when dictation is delivered into that
    /// project (a project rule with the same `heard` phrase wins).
    public static let projectRelativePath = ".orchestrator/dictation-vocabulary.md"
    public static func projectPath(projectRoot: String) -> String {
        (projectRoot as NSString).appendingPathComponent(projectRelativePath)
    }

    public static var template: String { AssistantHome.seedDictationVocabulary }

    /// Create the file with the commented template if it doesn't exist.
    @discardableResult
    public static func ensureFile() -> String {
        if !FileManager.default.fileExists(atPath: path) {
            try? template.write(toFile: path, atomically: true, encoding: .utf8)
        }
        return path
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: [String: (mtime: Date, snapshot: Snapshot)] = [:]

    /// Entries for a dictation delivered into `projectRoot` (nil = no
    /// project context: global file only). Each file is re-parsed only
    /// when its mtime changes.
    public static func load(projectRoot: String? = nil) -> Snapshot {
        let global = loadFile(path)
        guard let projectRoot else { return global }
        return merge(global: global, project: loadFile(projectPath(projectRoot: projectRoot)))
    }

    /// Project entries first so they outrank a global rule for the same
    /// phrase; duplicate `heard` phrases and terms collapse.
    public static func merge(global: Snapshot, project: Snapshot) -> Snapshot {
        var seen = Set<String>()
        var out = Snapshot()
        for e in project.replacements + global.replacements where seen.insert(e.heard.lowercased()).inserted {
            out.replacements.append(e)
        }
        var seenTerms = Set<String>()
        for t in project.terms + global.terms where seenTerms.insert(t.lowercased()).inserted {
            out.terms.append(t)
        }
        return out
    }

    private static func loadFile(_ path: String) -> Snapshot {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        guard let mtime = attrs?[.modificationDate] as? Date else { return Snapshot() }
        lock.lock(); defer { lock.unlock() }
        if let hit = cached[path], hit.mtime == mtime { return hit.snapshot }
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        let snapshot = parse(text)
        cached[path] = (mtime, snapshot)
        return snapshot
    }

    /// Parse the file body. Skips `#` comments / markdown headings, blank
    /// lines, and everything inside ``` fences — the seed's format
    /// explainer lives in a fence, and an earlier parser fed its literal
    /// example lines ("Some Term", "heard phrase => what I meant") to the
    /// model as real vocabulary, which then leaked into transcripts.
    public static func parse(_ text: String) -> Snapshot {
        var snap = Snapshot()
        var inFence = false
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inFence.toggle(); continue }
            guard !inFence, !line.isEmpty, !line.hasPrefix("#") else { continue }
            if let range = line.range(of: "=>") {
                let heard = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                let meant = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
                if !heard.isEmpty { snap.replacements.append(Entry(heard: heard, meant: meant)) }
            } else {
                snap.terms.append(line)
            }
        }
        return snap
    }

    /// Apply the `=>` replacements (whole-word, case-insensitive). Longest
    /// "heard" phrases first so a longer rule isn't pre-empted by a shorter
    /// one it contains.
    public static func applyReplacements(_ text: String, using snapshot: Snapshot) -> String {
        var out = text
        for entry in snapshot.replacements.sorted(by: { $0.heard.count > $1.heard.count }) {
            let pattern = "(?i)(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: entry.heard) + "(?![\\p{L}\\p{N}])"
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let replacement = NSRegularExpression.escapedTemplate(for: entry.meant)
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: replacement)
        }
        return out
    }

    /// Extra instruction block for the on-device cleanup model.
    public static func promptBlock(_ snapshot: Snapshot) -> String {
        guard !snapshot.isEmpty else { return "" }
        var lines = ["", "The speaker is not a native English speaker. Their custom vocabulary:"]
        if !snapshot.terms.isEmpty {
            lines.append("- Words and names they use (prefer these when a phrase sounds like one): " + snapshot.terms.joined(separator: ", "))
        }
        if !snapshot.replacements.isEmpty {
            lines.append("- Known mishearings and what they actually mean:")
            for e in snapshot.replacements.prefix(60) { lines.append("  \"\(e.heard)\" → \"\(e.meant)\"") }
        }
        return lines.joined(separator: "\n")
    }
}
