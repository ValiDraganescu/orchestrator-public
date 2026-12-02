import Foundation

/// Names a note from its TEXT with Claude Haiku (`claude -p --model haiku`).
///
/// Pictures never reach the model: screenshots become a bare
/// "[screenshot]" marker (no file name, no path), the run has every tool
/// disabled (`--tools ""`), and the instructions say to title from the
/// text alone and never open an image or file.
///
/// Runs through `ClaudePrint` (empty scratch directory), skips MCP servers
/// and skills, and saves no session.
public enum NoteTitler {
    /// Longest note text sent; a title only needs the gist.
    static let maxInputCharacters = 12_000
    static let timeout: TimeInterval = 45

    static let instructions = """
    You title notes. Reply with ONLY a short, specific title (3 to 8 words) for the note text the user sends: \
    no quotes, no markdown, no trailing period, no preamble, nothing else.
    Base the title ONLY on the note's text. The note's pictures were left out on purpose ("[screenshot]" marks \
    where one was): never try to open, read or describe any image or file.
    If the text is empty or meaningless, reply with exactly: none
    """

    /// What the model sees: the prose in order, each picture reduced to
    /// "[screenshot]". Nil when the note has no prose to title from.
    public static func input(for doc: NoteDocument) -> String? {
        guard doc.firstText != nil else { return nil }
        let parts = doc.blocks.map { block -> String in
            switch block {
            case .text(let text): return text
            case .image: return "[screenshot]"
            }
        }
        let text = parts.joined(separator: "\n\n")
        return text.count > maxInputCharacters ? String(text.prefix(maxInputCharacters)) : text
    }

    /// The title in the model's reply, tidied: first line only, no
    /// "Title:" label, quotes, markdown or trailing period, at most 80
    /// characters. Nil for "none", empty or chatter.
    public static func parseTitle(_ output: String) -> String? {
        guard var line = output
            .split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { !$0.isEmpty }) else { return nil }
        line = line.replacingOccurrences(of: #"^(?i)title\s*:\s*"#, with: "", options: .regularExpression)
        let wrappers = CharacterSet(charactersIn: "\"'“”‘’*_`#").union(.whitespaces)
        line = line.trimmingCharacters(in: wrappers)
        while line.hasSuffix(".") { line.removeLast() }
        line = line.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        guard !line.isEmpty, line.lowercased() != "none" else { return nil }
        guard line.count > 80 else { return line }
        let cut = line.prefix(80)
        return String(cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)])
    }

    public static let arguments = [
        "-p",
        "--model", "haiku",
        "--tools", "",
        "--no-session-persistence",
        "--strict-mcp-config",
        "--disable-slash-commands",
        "--output-format", "text",
        "--system-prompt", instructions,
    ]

    /// Ask Haiku for a title. Nil when the note has no text, `claude` is
    /// missing, or the run fails / times out (logged). Never on the main
    /// thread.
    public static func generate(for doc: NoteDocument) async -> String? {
        guard let text = input(for: doc),
              let reply = await ClaudePrint.run(arguments: arguments, input: text,
                                                timeout: timeout, label: "NoteTitler") else { return nil }
        let title = parseTitle(reply)
        if title == nil { Log.info("NoteTitler: no usable title in reply \(reply.prefix(200).debugDescription)") }
        return title
    }
}
