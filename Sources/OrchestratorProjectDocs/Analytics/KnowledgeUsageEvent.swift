import Foundation

/// One use of a project's knowledge base by an agent: a search, an open, a write or a check.
public struct KnowledgeUsageEvent: Equatable, Sendable {
    /// `index`: the agent was launched with knowledge/INDEX.md in its prompt (hitCount = documents listed).
    public enum Kind: String, Sendable { case search, open, write, check, index }
    /// `tool`: a docs_* tool. `file`: the agent's own file tools (Read, Edit, Write, Grep, Glob).
    /// `shell`: a Bash command (cat, rg, …). `launch`: the launch prompt (kind .index only).
    public enum Source: String, Sendable { case tool, file, shell, launch }

    /// The longest query kept, in characters.
    public static let queryLimit = 500
    /// The most hit slugs kept for one search.
    public static let hitLimit = 30

    public var id: Int64            // 0 until stored
    public var at: Date
    public var project: UUID
    public var session: UUID?       // the caller's terminal; nil when the caller is not one
    public var agent: String        // the terminal's name at the time; "" when unknown
    public var kind: Kind
    public var source: Source
    public var slug: String?        // open, write: the document (file name without .md); INDEX.md is "INDEX"
    public var query: String?       // search: the words, or the Grep pattern; at most 500 characters
    public var hits: [String]       // search by tool: the slugs returned, best first, at most 30; else []
    public var hitCount: Int?       // search by tool: how many were returned; nil for a file search

    public init(id: Int64 = 0, at: Date = Date(), project: UUID, session: UUID?, agent: String = "",
                kind: Kind, source: Source, slug: String? = nil, query: String? = nil,
                hits: [String] = [], hitCount: Int? = nil) {
        self.id = id
        self.at = at
        self.project = project
        self.session = session
        self.agent = agent
        self.kind = kind
        self.source = source
        self.slug = slug
        self.query = query
        self.hits = hits
        self.hitCount = hitCount
    }

    /// The event as it is stored: the query cut at `queryLimit`, the hits at `hitLimit`.
    var capped: KnowledgeUsageEvent {
        var copy = self
        if let query, query.count > Self.queryLimit { copy.query = String(query.prefix(Self.queryLimit)) }
        if hits.count > Self.hitLimit { copy.hits = Array(hits.prefix(Self.hitLimit)) }
        return copy
    }
}

/// One agent terminal's work, as far as the hooks show it.
public struct AgentWorkRecord: Equatable, Sendable {
    public var project: UUID
    public var session: UUID
    public var agent: String        // the latest name seen
    public var firstSeen: Date
    public var lastSeen: Date
    public var toolCalls: Int
    public var codeEdits: Int       // Edit / Write / MultiEdit / NotebookEdit outside the docs folder
    public var firstCodeEditAt: Date?

    public init(project: UUID, session: UUID, agent: String, firstSeen: Date, lastSeen: Date,
                toolCalls: Int, codeEdits: Int, firstCodeEditAt: Date?) {
        self.project = project
        self.session = session
        self.agent = agent
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.toolCalls = toolCalls
        self.codeEdits = codeEdits
        self.firstCodeEditAt = firstCodeEditAt
    }
}
