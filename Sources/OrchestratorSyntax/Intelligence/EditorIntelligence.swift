import Foundation

/// What a completion item is, for its icon and color: LSP's
/// `CompletionItemKind` numbering, so a server's kind maps one to one.
public enum CompletionKind: Int, Sendable, CaseIterable {
    case text = 1, method, function, constructor, field, variable, `class`, interface, module, property
    case unit, value, `enum`, keyword, snippet, color, file, reference, folder, enumMember
    case constant, `struct`, event, `operator`, typeParameter
}

/// A replacement in a document, in UTF-16 offsets of its text at the time
/// the completion was asked for.
public struct CodeTextEdit: Sendable, Equatable {
    public var range: NSRange
    public var text: String

    public init(range: NSRange, text: String) {
        self.range = range
        self.text = text
    }
}

/// One suggestion, from a language server, the worktree's index or the
/// document's own words. Offsets are UTF-16 in the document as it was when
/// the completion was asked for; the editor carries them forward as the
/// user keeps typing.
public struct CodeCompletion: Sendable, Identifiable {
    public enum Source: Sendable, Equatable {
        /// A language server, by its display name ("TypeScript").
        case server(String)
        /// The worktree's symbol index (another file declares it).
        case index
        /// A word of this document.
        case words
        case keyword
    }

    public let id: Int
    public var label: String
    /// Right after the label, unemphasised: a signature (`(a, b)`).
    public var labelDetail: String?
    /// At the end of the row: where it comes from (`./env`, a module).
    public var labelDescription: String?
    /// The type or signature, shown in the details pane.
    public var detail: String?
    /// Markdown.
    public var documentation: String?
    public var kind: CompletionKind
    /// What the typed text is matched against.
    public var filterText: String
    /// The server's order among equal matches.
    public var sortText: String
    public var preselect: Bool
    public var deprecated: Bool
    public var insertText: String
    /// `insertText` is an LSP snippet (`$1`, `${2:name}`, `$0`).
    public var isSnippet: Bool
    /// Replaced on Return: nil = the word before the caret.
    public var insertRange: NSRange?
    /// Replaced on Tab (the whole word under the caret): nil = `insertRange`.
    public var replaceRange: NSRange?
    /// Other edits made with it (an auto-import at the top of the file).
    public var additionalEdits: [CodeTextEdit]
    /// Typing one of these accepts the item, then types the character.
    public var commitCharacters: [String]
    public var source: Source
    /// The details pane asks the source for documentation and edits.
    public var needsResolve: Bool

    public init(id: Int, label: String, labelDetail: String? = nil, labelDescription: String? = nil,
                detail: String? = nil, documentation: String? = nil, kind: CompletionKind,
                filterText: String? = nil, sortText: String? = nil, preselect: Bool = false, deprecated: Bool = false,
                insertText: String? = nil, isSnippet: Bool = false, insertRange: NSRange? = nil, replaceRange: NSRange? = nil,
                additionalEdits: [CodeTextEdit] = [], commitCharacters: [String] = [], source: Source, needsResolve: Bool = false) {
        self.id = id
        self.label = label
        self.labelDetail = labelDetail
        self.labelDescription = labelDescription
        self.detail = detail
        self.documentation = documentation
        self.kind = kind
        self.filterText = filterText ?? label
        self.sortText = sortText ?? label
        self.preselect = preselect
        self.deprecated = deprecated
        self.insertText = insertText ?? label
        self.isSnippet = isSnippet
        self.insertRange = insertRange
        self.replaceRange = replaceRange
        self.additionalEdits = additionalEdits
        self.commitCharacters = commitCharacters
        self.source = source
        self.needsResolve = needsResolve
    }
}

/// Why completion was asked for.
public enum CompletionTrigger: Sendable, Equatable {
    /// ⌃Space, or typing a word.
    case invoked
    /// A character the source asked to be triggered by (`.`, `"`, `/`).
    case character(String)
    /// More typing after an answer that said it was incomplete.
    case incomplete
}

public struct CompletionAnswer: Sendable {
    public var items: [CodeCompletion]
    /// Typing more must ask again rather than filter these.
    public var isIncomplete: Bool
    /// Shown in the list's footer, e.g. "TypeScript is starting…".
    public var status: String?

    public init(items: [CodeCompletion], isIncomplete: Bool = false, status: String? = nil) {
        self.items = items
        self.isIncomplete = isIncomplete
        self.status = status
    }
}

/// What the editor asks of its worktree's code intelligence
/// (`OrchestratorCodeIntel.CodeWorkspace`): it keeps the open document in
/// sync and answers completions. Every edit is reported in order, as the
/// range it replaced in the previous text and what it put there.
@MainActor
public protocol EditorIntelligence: AnyObject {
    func documentOpened(path: String, language: SyntaxLanguage?, text: String)
    func documentChanged(path: String, replacing range: NSRange, with text: String)
    func documentClosed(path: String)
    /// Characters that open the list by themselves in this document.
    func triggerCharacters(path: String) -> Set<String>
    func complete(path: String, offset: Int, trigger: CompletionTrigger) async -> CompletionAnswer
    /// The item with its documentation and edits filled in.
    func resolve(_ item: CodeCompletion, path: String) async -> CodeCompletion
}
