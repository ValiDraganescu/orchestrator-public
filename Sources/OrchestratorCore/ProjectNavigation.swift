import Foundation

/// Which checkout of a project is picked: the Team section, Files, new
/// terminals and Runs follow it.
public enum WorktreeScope: Hashable, Sendable {
    /// Agents in the project's main checkout (no `worktreePath`).
    case main
    /// Agents in one linked worktree, keyed by its normalized root path.
    case worktree(path: String)
}

/// What a project's content pane shows. Mutually exclusive by construction:
/// a project has one selection, never a terminal *and* a library item.
public enum ProjectSelection: Hashable, Sendable {
    case session(UUID)
    case runConfig(String)
    case systemPrompt
    /// Project ▸ Library ▸ Security (CVE Watch).
    case security
    /// Project ▸ Library ▸ Databases (Postgres explorer).
    case databases
}

/// A project docs page (Library ▸ Features / Knowledge / Issues / Project tree). It opens on
/// the left of the content pane, where an open file goes, so the selected terminal stays beside
/// it on the right (`ProjectNavigation.docsPage`).
public enum DocsPage: String, Hashable, Sendable {
    case features
    case knowledge
    case issues
    case projectTree
}

/// One side of the content pane's file / terminal split.
public enum ContentPane: String, Hashable, Sendable {
    /// The open file or docs page, on the left.
    case files
    /// The selection (terminal, agent, run, library item), on the right.
    case terminal
}

/// What the sidebar's Files mode lists: the file tree, or git's pending
/// changes of the picked checkout.
public enum FilesView: String, Hashable, Sendable {
    case tree
    case changes
}

/// Where the user was inside one project: the selected row, the worktree
/// the Team section is narrowed to, the last agent opened in each
/// checkout, Tree or Changes, and the file / terminal split.
///
/// Navigation state is **per project, never global** (CLAUDE.md →
/// "Navigation state belongs to the place"): leaving a project and coming
/// back must land on exactly what was showing. Stored on `RootProject` and
/// persisted in `state.json`, so it also survives relaunch.
///
/// Encoded as flat optional strings with a decoder that never throws: an
/// unknown value written by a newer build degrades to the default instead
/// of failing the whole `state.json` decode.
public struct ProjectNavigation: Equatable, Sendable, Codable {
    public var selection: ProjectSelection?
    public var worktreeScope: WorktreeScope
    /// Tree or Changes in the sidebar.
    public var filesView: FilesView = .tree
    /// The agent last opened under each worktree scope, so switching back
    /// to a checkout lands on the agent you left there.
    public var lastAgents: [WorktreeScope: UUID]
    /// The side of the file / terminal split folded away (the other one
    /// fills the pane); nil = both showing. One value, so only one side
    /// can ever be collapsed.
    public var collapsedPane: ContentPane?
    /// The file viewer's share of the split's width; nil = half.
    public var filesFraction: Double?
    /// The docs page open on the left of the split, over the open file; nil = none. Opening a
    /// file closes it.
    public var docsPage: DocsPage?

    public init(selection: ProjectSelection? = nil, worktreeScope: WorktreeScope = .main,
                lastAgents: [WorktreeScope: UUID] = [:]) {
        self.selection = selection
        self.worktreeScope = worktreeScope
        self.lastAgents = lastAgents
    }

    public var sessionID: UUID? {
        if case .session(let id) = selection { return id }
        return nil
    }

    private enum CodingKeys: String, CodingKey {
        case selection, selectionValue, scope, scopePath, filesView, lastAgents, collapsedPane, filesFraction, docsPage
    }

    public init(from decoder: Decoder) throws {
        self.init()
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        let kind = (try? c.decodeIfPresent(String.self, forKey: .selection)) ?? nil
        let value = (try? c.decodeIfPresent(String.self, forKey: .selectionValue)) ?? nil
        switch kind {
        case "session": selection = value.flatMap(UUID.init(uuidString:)).map(ProjectSelection.session)
        case "runConfig": selection = value.map(ProjectSelection.runConfig)
        case "systemPrompt": selection = .systemPrompt
        case "security": selection = .security
        case "databases": selection = .databases
        default: selection = nil
        }
        // A docs page was a selection before it moved beside the terminal (2026-11-20).
        docsPage = ((try? c.decodeIfPresent(String.self, forKey: .docsPage)) ?? nil).flatMap(DocsPage.init(rawValue:))
            ?? kind.flatMap(DocsPage.init(rawValue:))
        let scope = (try? c.decodeIfPresent(String.self, forKey: .scope)) ?? nil
        let scopePath = (try? c.decodeIfPresent(String.self, forKey: .scopePath)) ?? nil
        switch scope {
        case "main": worktreeScope = .main
        case "worktree": worktreeScope = scopePath.map { .worktree(path: $0) } ?? .main
        default: worktreeScope = .main
        }
        filesView = ((try? c.decodeIfPresent(String.self, forKey: .filesView)) ?? nil).flatMap(FilesView.init(rawValue:)) ?? .tree
        let agents = ((try? c.decodeIfPresent([String: String].self, forKey: .lastAgents)) ?? nil) ?? [:]
        for (key, value) in agents {
            if let scope = WorktreeScope(storageKey: key), let id = UUID(uuidString: value) { lastAgents[scope] = id }
        }
        collapsedPane = ((try? c.decodeIfPresent(String.self, forKey: .collapsedPane)) ?? nil).flatMap(ContentPane.init(rawValue:))
        filesFraction = (try? c.decodeIfPresent(Double.self, forKey: .filesFraction)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch selection {
        case .session(let id):
            try c.encode("session", forKey: .selection)
            try c.encode(id.uuidString, forKey: .selectionValue)
        case .runConfig(let name):
            try c.encode("runConfig", forKey: .selection)
            try c.encode(name, forKey: .selectionValue)
        case .systemPrompt:
            try c.encode("systemPrompt", forKey: .selection)
        case .security:
            try c.encode("security", forKey: .selection)
        case .databases:
            try c.encode("databases", forKey: .selection)
        case nil:
            break
        }
        switch worktreeScope {
        case .main: break
        case .worktree(let path):
            try c.encode("worktree", forKey: .scope)
            try c.encode(path, forKey: .scopePath)
        }
        if filesView != .tree { try c.encode(filesView.rawValue, forKey: .filesView) }
        if !lastAgents.isEmpty {
            try c.encode(
                Dictionary(lastAgents.map { ($0.key.storageKey, $0.value.uuidString) }, uniquingKeysWith: { first, _ in first }),
                forKey: .lastAgents)
        }
        try c.encodeIfPresent(collapsedPane?.rawValue, forKey: .collapsedPane)
        try c.encodeIfPresent(filesFraction, forKey: .filesFraction)
        try c.encodeIfPresent(docsPage?.rawValue, forKey: .docsPage)
    }
}

extension WorktreeScope {
    /// Dictionary key for `ProjectNavigation.lastAgents` in `state.json`.
    var storageKey: String {
        switch self {
        case .main: return "main"
        case .worktree(let path): return "worktree:" + path
        }
    }

    init?(storageKey key: String) {
        switch key {
        case "main": self = .main
        default:
            guard key.hasPrefix("worktree:"), key.count > "worktree:".count else { return nil }
            self = .worktree(path: String(key.dropFirst("worktree:".count)))
        }
    }
}

extension WorktreeScope {
    /// The checkout `session` belongs to: its worktree group, or `.main`
    /// when it has no worktree (or its worktree is the project root).
    /// `keys` is `WorktreeTeamGrouping.worktreeKeys(in: root)` — pass it in
    /// so a body walking every row computes it once.
    @MainActor
    public static func of(_ session: TerminalSession, keys: [String], rootPath: String) -> WorktreeScope {
        guard let key = WorktreeTeamGrouping.groupKey(for: session, roots: keys),
              key != WorktreeTeamGrouping.normalize(rootPath) else { return .main }
        return .worktree(path: key)
    }

    /// Whether the Team section shows `session` under this scope.
    @MainActor
    public func includes(_ session: TerminalSession, keys: [String], rootPath: String) -> Bool {
        self == Self.of(session, keys: keys, rootPath: rootPath)
    }
}

/// One linked worktree as `git worktree list` reports it.
public struct LinkedWorktree: Hashable, Sendable {
    public let path: String
    /// Short branch name; nil on a detached HEAD.
    public let branch: String?

    public init(path: String, branch: String?) {
        self.path = path
        self.branch = branch
    }

    public var name: String { (path as NSString).lastPathComponent }
}

extension Worktrees {
    /// Parse `git worktree list --porcelain`, dropping the first entry (the
    /// main checkout) and bare repos. Paths are normalized the same way as
    /// session worktree keys so the two match.
    public static func parseLinkedWorktrees(_ porcelain: String) -> [LinkedWorktree] {
        var out: [LinkedWorktree] = []
        var path: String?
        var branch: String?
        var bare = false
        var index = 0
        func flush() {
            defer { path = nil; branch = nil; bare = false }
            guard let p = path else { return }
            if index > 0, !bare {
                out.append(LinkedWorktree(path: WorktreeTeamGrouping.normalize(p), branch: branch))
            }
            index += 1
        }
        for raw in porcelain.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("worktree ") {
                if path != nil { flush() }
                path = String(line.dropFirst("worktree ".count))
            } else if line.hasPrefix("branch ") {
                let ref = String(line.dropFirst("branch ".count))
                branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
            } else if line == "bare" {
                bare = true
            }
        }
        flush()
        return out
    }

    /// Linked worktrees of the repo at `repoPath`. Spawns git — never call
    /// from a view body.
    public static func linkedWorktrees(repoPath: String) -> [LinkedWorktree] {
        let r = runGit(args: ["worktree", "list", "--porcelain"], cwd: repoPath)
        guard r.exit == 0 else { return [] }
        return parseLinkedWorktrees(r.stdout)
    }
}

extension RootProject {
    /// Every Claude session in the project, depth-first in tree order —
    /// the Team section's input.
    public var claudeAgents: [TerminalSession] {
        var out: [TerminalSession] = []
        func walk(_ list: [TerminalSession]) {
            for s in list {
                if s.isClaudeTerminal { out.append(s) }
                walk(s.children)
            }
        }
        walk(children)
        return out
    }
}

extension RootProject {
    /// `paths` (linked worktrees, normalized) in the user's tab order:
    /// those in `worktreeOrder` first, as ordered there, then the rest in
    /// the order given.
    public func orderedWorktreePaths(_ paths: [String]) -> [String] {
        Self.ordered(paths, by: worktreeOrder)
    }

    /// Agent tab ids in the user's order (`sessionTabOrder`); new tabs
    /// follow in the order given.
    public func orderedSessionTabIDs(_ ids: [String]) -> [String] {
        Self.ordered(ids, by: sessionTabOrder)
    }

    /// Records a drag over the visible tabs, keeping the place of ids that
    /// aren't shown now (another checkout's agents): each visible id takes
    /// the next slot the visible ids held.
    public func reorderSessionTabs(visible: [String], to newVisible: [String]) {
        let full = sessionTabOrder + visible.filter { !sessionTabOrder.contains($0) }
        let shown = Set(visible)
        var queue = newVisible[...]
        sessionTabOrder = full.map { id in
            guard shown.contains(id), let next = queue.popFirst() else { return id }
            return next
        }
    }

    /// A run configuration's tab id, in `favoriteTabs` and `sessionTabOrder`.
    public static func runTabID(_ configName: String) -> String { "run:" + configName }

    /// The run configuration a tab id names, nil for a session.
    public static func runConfigName(ofTabID id: String) -> String? {
        id.hasPrefix("run:") ? String(id.dropFirst(4)) : nil
    }

    public func isFavoriteTab(_ id: String) -> Bool { favoriteTabs.contains(id) }

    /// Marks or unmarks a terminal / run as a favorite tab. A new favorite
    /// goes last in the bar; an unmarked one leaves the tab order too.
    public func setFavoriteTab(_ id: String, _ favorite: Bool) {
        if favorite {
            guard !favoriteTabs.contains(id) else { return }
            favoriteTabs.append(id)
            sessionTabOrder.removeAll { $0 == id }
        } else {
            favoriteTabs.removeAll { $0 == id }
            sessionTabOrder.removeAll { $0 == id }
        }
    }

    /// A renamed run configuration keeps its favorite tab and its place.
    public func renameRunTab(from oldName: String, to newName: String) {
        let old = Self.runTabID(oldName), new = Self.runTabID(newName)
        favoriteTabs = favoriteTabs.map { $0 == old ? new : $0 }
        sessionTabOrder = sessionTabOrder.map { $0 == old ? new : $0 }
    }

    static func ordered(_ paths: [String], by order: [String]) -> [String] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let known = paths.filter { rank[$0] != nil }.sorted { rank[$0]! < rank[$1]! }
        return known + paths.filter { rank[$0] == nil }
    }
}

extension TerminalSession {
    /// Agents that belong to a Library page and live only there (the DB
    /// agent in Library ▸ Databases' side panel), never in the workspace's
    /// tabs, agent lists or checkout switching.
    public static let libraryAgentNames: Set<String> = ["orc-db"]

    public var isLibraryAgent: Bool {
        isClaudeTerminal && agent.map(Self.libraryAgentNames.contains) == true
    }
}

extension RootProject {
    /// The agents the workspace shows (tabs, "+" list, worktree picker,
    /// checkout switching): every Claude session but the Library's own.
    public var workspaceAgents: [TerminalSession] {
        claudeAgents.filter { !$0.isLibraryAgent }
    }
}
