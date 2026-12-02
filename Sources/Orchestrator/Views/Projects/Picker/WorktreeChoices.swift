import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// One checkout of a project: a row of `WorktreePicker`.
struct WorktreeChoice: Identifiable {
    let scope: WorktreeScope
    let name: String
    let detail: String
    let color: Color?
    let symbol: String
    let agents: [TerminalSession]
    /// The checkout of the agent that spawned this worktree's agents, when
    /// that's another checkout: the picker nests this row under it.
    var owner: WorktreeScope? = nil

    /// The worktree's generated icon (`WorktreeIconService`), in place of
    /// `symbol`; nil for main and until Claude has drawn one.
    @MainActor var image: Image? {
        if case .worktree(let path) = scope { return WorktreeIconImage.image(forPath: path) }
        return nil
    }
    @MainActor var iconHelp: String? {
        if case .worktree(let path) = scope { return WorktreeIconImage.help(forPath: path) }
        return nil
    }

    var id: WorktreeScope { scope }
    /// The checkout's branch; nil on a detached HEAD.
    var branch: String? { detail.isEmpty ? nil : detail }
    var waiting: Int { agents.filter { $0.isRunning && $0.activity.needsInput }.count }
}

@MainActor
enum WorktreeChoices {
    /// Main checkout, then every linked worktree in the user's tab order
    /// (`RootProject.worktreeOrder`) — from `git worktree list` and from
    /// agents' worktree paths, so a worktree shows up before git is
    /// re-probed and a worktree with no agent yet still shows up.
    /// Body-safe: pure reads of cached state.
    static func choices(for root: RootProject) -> [WorktreeChoice] {
        let agents = root.workspaceAgents
        let keys = WorktreeTeamGrouping.worktreeKeys(in: root)
        let rootKey = WorktreeTeamGrouping.normalize(root.cwd)
        var byScope: [WorktreeScope: [TerminalSession]] = [:]
        for agent in agents {
            byScope[WorktreeScope.of(agent, keys: keys, rootPath: root.cwd), default: []].append(agent)
        }
        var out = [WorktreeChoice(
            scope: .main, name: "main checkout", detail: root.currentBranch ?? "",
            color: nil, symbol: "house.fill", agents: byScope[.main] ?? []
        )]
        var paths: [String] = []
        var branches: [String: String] = [:]
        for linked in root.linkedWorktrees where linked.path != rootKey {
            paths.append(linked.path)
            if let b = linked.branch { branches[linked.path] = b }
        }
        for key in keys where key != rootKey && !paths.contains(key) {
            paths.append(key)
        }
        for path in root.orderedWorktreePaths(paths) {
            let members = byScope[.worktree(path: path)] ?? []
            let branch = branches[path] ?? members.lazy.compactMap(\.worktreeBranch).first ?? ""
            out.append(WorktreeChoice(
                scope: .worktree(path: path),
                name: (path as NSString).lastPathComponent,
                detail: branch,
                color: root.worktreeColor(forPath: path).swiftUIColor,
                symbol: "arrow.triangle.branch",
                agents: members
            ))
        }
        return withOwners(out, keys: keys, rootPath: root.cwd, recorded: root.worktreeOwners)
    }

    /// Sets each worktree's `owner`: the checkout recorded as its maker
    /// (`RootProject.worktreeOwners`), else the checkout of the first of its
    /// agents spawned by an agent in another checkout. An owner that isn't
    /// a row, or that would loop back to the row (A under B under A), is
    /// dropped.
    private static func withOwners(_ choices: [WorktreeChoice], keys: [String], rootPath: String, recorded: [String: String]) -> [WorktreeChoice] {
        let scopes = Set(choices.map(\.scope))
        let rootKey = WorktreeTeamGrouping.normalize(rootPath)
        var owners: [WorktreeScope: WorktreeScope] = [:]
        for choice in choices where choice.scope != .main {
            if case .worktree(let path) = choice.scope, let ownerPath = recorded[path] {
                let scope: WorktreeScope = ownerPath == rootKey ? .main : .worktree(path: ownerPath)
                if scope != choice.scope, scopes.contains(scope) {
                    owners[choice.scope] = scope
                    continue
                }
            }
            for agent in choice.agents {
                guard let owner = agent.ownerAgent else { continue }
                let scope = WorktreeScope.of(owner, keys: keys, rootPath: rootPath)
                if scope != choice.scope, scopes.contains(scope) {
                    owners[choice.scope] = scope
                    break
                }
            }
        }
        for start in Array(owners.keys) {
            var seen: Set<WorktreeScope> = [start]
            var at = owners[start]
            while let next = at {
                if seen.contains(next) { owners[start] = nil; break }
                seen.insert(next)
                at = owners[next]
            }
        }
        return choices.map { choice in
            var c = choice
            c.owner = owners[choice.scope]
            return c
        }
    }

    /// One row of the picker's popover: a checkout at its indent level.
    struct OutlineRow: Identifiable {
        let choice: WorktreeChoice
        let depth: Int
        /// Worktrees nested under this one (all levels).
        let descendants: Int
        let isExpanded: Bool
        var id: WorktreeScope { choice.scope }
    }

    /// The popover's rows: every checkout without an owner at the top (main
    /// first), each owned worktree under its owner, one level deeper,
    /// shown only while every row above it is expanded. The rows above
    /// `current` count as expanded, so the picked checkout always shows.
    static func outline(_ choices: [WorktreeChoice], expanded: Set<WorktreeScope>, current: WorktreeScope) -> [OutlineRow] {
        var kids: [WorktreeScope: [WorktreeChoice]] = [:]
        for choice in choices { if let owner = choice.owner { kids[owner, default: []].append(choice) } }
        var open = expanded
        var at = choices.first { $0.scope == current }?.owner
        while let scope = at, !open.contains(scope) {
            open.insert(scope)
            at = choices.first { $0.scope == scope }?.owner
        }
        func count(_ scope: WorktreeScope) -> Int {
            (kids[scope] ?? []).reduce(0) { $0 + 1 + count($1.scope) }
        }
        var rows: [OutlineRow] = []
        func add(_ choice: WorktreeChoice, depth: Int) {
            let isOpen = open.contains(choice.scope)
            rows.append(OutlineRow(choice: choice, depth: depth, descendants: count(choice.scope), isExpanded: isOpen))
            guard isOpen else { return }
            for kid in kids[choice.scope] ?? [] { add(kid, depth: depth + 1) }
        }
        let top = choices.filter { $0.owner == nil }
        for choice in top where choice.scope == .main { add(choice, depth: 0) }
        for choice in top where choice.scope != .main { add(choice, depth: 0) }
        return rows
    }

    /// The checkout Files mode browses: the picked worktree, else the
    /// project root.
    static func filesRoot(for root: RootProject, scope: WorktreeScope) -> String {
        let choices = choices(for: root)
        if case .worktree(let path) = resolved(scope, in: choices) { return path }
        return root.cwd
    }

    /// The scope as it can be shown: a persisted worktree that no longer
    /// exists reads as the main checkout (read-only — the record is left
    /// alone).
    static func resolved(_ scope: WorktreeScope, in choices: [WorktreeChoice]) -> WorktreeScope {
        choices.contains(where: { $0.scope == scope }) ? scope : .main
    }
}
