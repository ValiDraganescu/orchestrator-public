import Foundation
import OrchestratorCore

/// The words of a nudge (D10 of `features/homework-check/decisions.md`, design 02): a short
/// instruction, then at most 6 files and 3 knowledge documents, best first, each in backticks
/// with why it is there, then "and N more" when the list was cut. Only paths of the checkout
/// and slugs of the knowledge base are named, never a document's title or summary
/// (`security.md`); the words quoted from the text are cut short and cannot close the quote.
public enum HomeworkNudge {
    public static let maxFiles = 6
    public static let maxKnowledge = 3
    /// The most characters of a path or slug written in a nudge.
    public static let maxItem = 200
    /// The most characters of a quoted word.
    static let maxWord = 60

    public struct Item: Equatable, Sendable {
        public var kind: HomeworkNudgeRecord.Item.Kind
        /// A path relative to the checkout, or a slug.
        public var name: String
        public var mention: HomeworkMention.Kind
        public var words: [String]
    }

    /// `items`: every unread, not yet nudged mention, best first (files before documents).
    /// Returns the text and the items it named (the rest were cut).
    public static func text(items: [Item], trigger: HomeworkCheckCall.Trigger, feature: String?, phase: String?) -> (text: String, named: [Item]) {
        let files = items.filter { $0.kind == .file }
        let documents = items.filter { $0.kind == .knowledge }
        let named = Array(files.prefix(maxFiles)) + Array(documents.prefix(maxKnowledge))
        let more = items.count - named.count

        let label = feature.map { "Homework check (feature `\(clean($0, maxItem))`\(phase.map { ", \($0)" } ?? ""))" } ?? "Homework check"
        var lines: [String]
        switch trigger {
        case .answer: lines = ["\(label): before you go on, read what you talked about."]
        case .message: lines = ["\(label): the user's message talks about code you have not read in this session. Read it before you answer."]
        case .comment: lines = ["\(label): this comment talks about code you have not read in this session. Read it before you answer."]
        }
        for item in named { lines.append(line(item, trigger)) }
        if more > 0 { lines.append("- and \(more) more: run the check again by reading these first.") }
        lines.append("")
        lines.append(trigger == .answer
            ? "Read them, then check what you wrote against them and correct it. If one is not relevant, say so in one line and go on."
            : "If one is not relevant, say so in one line and go on.")
        return (lines.joined(separator: "\n"), named)
    }

    static func line(_ item: Item, _ trigger: HomeworkCheckCall.Trigger) -> String {
        let name = "`\(clean(item.name, maxItem))`"
        // The word that named it best (the first); the others are its other spellings.
        let quoted = "\"\(clean(item.words.first ?? item.name, maxWord))\""
        let who: String, whoAbout: String
        switch trigger {
        case .answer: (who, whoAbout) = ("you wrote", "which you wrote about")
        case .message: (who, whoAbout) = ("the user wrote", "which the user wrote")
        case .comment: (who, whoAbout) = ("the comment says", "which the comment says")
        }
        switch item.kind {
        case .file:
            return "- \(name): \(who) \(quoted)" + (trigger == .answer ? "; not read in this session." : ".")
        case .knowledge:
            if item.mention == .knowledgeCodeNames {
                let names = item.words.prefix(2).map { "`\(clean($0, maxWord))`" }.joined(separator: " and ")
                return "- knowledge \(name): it names \(names), \(whoAbout); not opened."
            }
            return "- knowledge \(name): \(who) \(quoted); not opened."
        }
    }

    /// One line, no backtick or double quote of its own, at most `limit` characters.
    static func clean(_ text: String, _ limit: Int) -> String {
        var out = String(text.map { $0 == "`" || $0 == "\"" ? "'" : ($0.isNewline || $0 == "\t" ? " " : $0) })
        if out.count > limit { out = String(out.prefix(limit - 1)) + "…" }
        return out
    }
}
