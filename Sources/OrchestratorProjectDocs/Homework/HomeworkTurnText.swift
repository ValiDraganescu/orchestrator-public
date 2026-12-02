import Foundation

/// What a Claude Code agent wrote in its current turn, read from its transcript (D7 of
/// `features/homework-check/decisions.md`; the rule measured in `spike.md`, question 2).
///
/// The turn begins at the latest prompt:
/// - a typed `user` entry (text, not a `tool_result`, not `isMeta`);
/// - an `isMeta` `user` entry whose text starts `<channel ` (a pushed message, agent idle);
/// - an attachment of type `queued_command` (a message pushed mid-turn).
///
/// Not prompts: `tool_result` entries, other `isMeta` entries ("Stop hook feedback:" among
/// them), hook attachments, sidechain (subagent) entries.
///
/// The file is read from its end, a chunk at a time, only as far back as the turn goes, and
/// never written. Only a transcript under a Claude config folder's `projects/` is read.
public enum HomeworkTurnText {
    public struct Turn: Equatable, Sendable {
        /// Every assistant text since the turn began, in order.
        public var texts: [String]
        /// What the agent's file tools wrote in the turn, by path: `Write`'s `content`,
        /// `Edit`'s `new_string`, `MultiEdit`'s `edits[].new_string`.
        public var written: [(path: String, text: String)]

        public static func == (a: Turn, b: Turn) -> Bool {
            a.texts == b.texts && a.written.map(\.path) == b.written.map(\.path) && a.written.map(\.text) == b.written.map(\.text)
        }
    }

    /// The most read from the end of a transcript (a turn longer than this is cut at its start).
    static let maxBytes = 8 << 20
    static let firstChunk = 256 << 10

    /// Whether `path` is a transcript the check may read: a `.jsonl` under `<config>/projects/`
    /// of one of `configDirs`, compared by real path.
    public static func isAllowed(_ path: String, configDirs: [String]) -> Bool {
        guard path.hasSuffix(".jsonl"), !path.contains("/../") else { return false }
        let real = KnowledgeUsageClassifier.Resolver.realPath(path)
        return configDirs.contains { dir in
            let projects = KnowledgeUsageClassifier.Resolver.realPath((dir as NSString).appendingPathComponent("projects"))
            return real.hasPrefix(projects + "/")
        }
    }

    /// The current turn of the transcript at `path`; nil when it cannot be read.
    public static func read(path: String) -> Turn? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        var length = min(UInt64(firstChunk), size)
        while true {
            try? handle.seek(toOffset: size - length)
            guard let data = try? handle.read(upToCount: Int(length)) else { return nil }
            let whole = length == size
            // The whole file, or as much as is ever read: what is there is the turn.
            if let turn = turn(in: data, cutAtStart: !whole, lastChunk: whole || length >= UInt64(maxBytes)) { return turn }
            length = min(length * 4, size, UInt64(maxBytes))
        }
    }

    /// The turn in `data` (the end of a transcript): nil when no prompt is in it and more of the
    /// file is before it. `cutAtStart`: `data` begins mid-file, so its first line is dropped.
    /// `lastChunk`: nothing more will be read, so everything in it is the turn when no prompt is found.
    static func turn(in data: Data, cutAtStart: Bool, lastChunk: Bool) -> Turn? {
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if cutAtStart, !lines.isEmpty { lines.removeFirst() }
        var entries: [[String: Any]] = []
        var found = false
        for line in lines.reversed() {
            guard let entry = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
            if entry["isSidechain"] as? Bool == true { continue }
            if isPrompt(entry) { found = true; break }
            entries.append(entry)
        }
        guard found || lastChunk else { return nil }
        var turn = Turn(texts: [], written: [])
        for entry in entries.reversed() where entry["type"] as? String == "assistant" {
            guard let content = (entry["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for item in content {
                switch item["type"] as? String {
                case "text":
                    if let text = item["text"] as? String, !text.isEmpty { turn.texts.append(text) }
                case "tool_use":
                    guard let input = item["input"] as? [String: Any], let path = input["file_path"] as? String else { continue }
                    switch item["name"] as? String {
                    case "Write": if let text = input["content"] as? String { turn.written.append((path, text)) }
                    case "Edit": if let text = input["new_string"] as? String { turn.written.append((path, text)) }
                    case "MultiEdit":
                        for edit in input["edits"] as? [[String: Any]] ?? [] {
                            if let text = edit["new_string"] as? String { turn.written.append((path, text)) }
                        }
                    default: break
                    }
                default: break
                }
            }
        }
        return turn
    }

    /// The spike's rule: a typed prompt, a pushed channel message, a message queued mid-turn.
    static func isPrompt(_ entry: [String: Any]) -> Bool {
        switch entry["type"] as? String {
        case "user":
            let content = (entry["message"] as? [String: Any])?["content"]
            let text: String?
            if let string = content as? String {
                text = string
            } else if let items = content as? [[String: Any]] {
                if items.contains(where: { $0["type"] as? String == "tool_result" }) { return false }
                text = items.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.first
            } else {
                return false
            }
            guard let text else { return false }
            if entry["isMeta"] as? Bool == true { return text.hasPrefix("<channel ") }
            return true
        case "attachment":
            return (entry["attachment"] as? [String: Any])?["type"] as? String == "queued_command"
        default:
            return false
        }
    }
}
