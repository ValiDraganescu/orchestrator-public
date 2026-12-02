import Foundation

/// One thing a text talks about: a file of the checkout or a knowledge document (D8 of
/// `features/homework-check/decisions.md`).
public struct HomeworkMention: Sendable, Equatable {
    public enum Target: Sendable, Hashable {
        /// A path relative to the checkout, as git lists it.
        case file(String)
        /// A knowledge document's slug.
        case knowledge(String)
    }

    /// How the text named it, strongest first (the order is the ranking).
    public enum Kind: Int, Sendable, Comparable {
        /// A path of the file: absolute, relative to the checkout, or its last folders and name.
        case path
        /// The file's name with its extension.
        case fileName
        /// A code name that is the file's name without its extension.
        case baseName
        /// A code name declared in the file (`class`, `func`, …).
        case declaration
        /// The document's slug, title or path.
        case knowledgeName
        /// At least two code names or file names the document writes in backticks.
        case knowledgeCodeNames
        /// Every word of the document's slug.
        case knowledgeSlugWords

        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }

        /// For logs and the socket command: `path`, `file_name`, …
        public var label: String {
            switch self {
            case .path: return "path"
            case .fileName: return "file_name"
            case .baseName: return "base_name"
            case .declaration: return "declaration"
            case .knowledgeName: return "knowledge_name"
            case .knowledgeCodeNames: return "knowledge_code_names"
            case .knowledgeSlugWords: return "knowledge_slug_words"
            }
        }
    }

    public let target: Target
    /// The strongest way the text named it.
    public let kind: Kind
    /// The words of the text that matched, as written, in the order they came.
    public let words: [String]
}

/// What `HomeworkMentions.find` returns.
public struct HomeworkMentionResult: Sendable, Equatable {
    /// Files first (best first: a path before a file name before a code name, then in the
    /// order the text named them), then knowledge documents (strongest match first).
    public var mentions: [HomeworkMention]
    /// The text held more than `candidateLimit` names, or the budget ran out: mentions late
    /// in the text, or names `git grep` had not answered for, may be missing.
    public var cutShort: Bool
    /// How many `git grep` processes were started.
    public var grepRuns: Int

    public var files: [String] {
        mentions.compactMap { if case .file(let path) = $0.target { return path } else { return nil } }
    }

    public var knowledge: [String] {
        mentions.compactMap { if case .knowledge(let slug) = $0.target { return slug } else { return nil } }
    }
}
