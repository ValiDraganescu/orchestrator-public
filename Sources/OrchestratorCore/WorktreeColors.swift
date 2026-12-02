import Foundation

/// Palette a worktree is tinted with in the Team sidebar. Every Team agent
/// whose `worktreePath` lives in the same worktree shares the color, so a
/// glance at the sidebar shows which agents work on the same checkout.
/// Persisted by raw value in `RootProject.worktreeColors`; the SwiftUI
/// `Color` mapping lives in the app target.
public enum WorktreeColor: String, CaseIterable, Codable, Sendable {
    case blue, purple, pink, orange, yellow, teal, indigo, mint, red, brown

    public var displayName: String { rawValue.capitalized }

    /// Stable fallback for a worktree that has no assignment yet (body-safe:
    /// pure function of the path). FNV-1a, since `String.hashValue` is
    /// seeded per process and would reshuffle colors every launch.
    public static func fallback(forPath path: String) -> WorktreeColor {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return allCases[Int(hash % UInt64(allCases.count))]
    }

    /// The palette entry used least among `inUse`, ties broken by palette
    /// order — so the first few worktrees of a project never share a color.
    public static func leastUsed(among inUse: [WorktreeColor]) -> WorktreeColor {
        var counts: [WorktreeColor: Int] = [:]
        for c in inUse { counts[c, default: 0] += 1 }
        return allCases.min { counts[$0, default: 0] < counts[$1, default: 0] } ?? .blue
    }
}

/// One worktree's slice of the Team section: the agent that owns it (the
/// one the worktree was spawned with, else the first in tree order) and the
/// other agents opened inside it.
public struct WorktreeTeamGroup {
    public let path: String
    public let leader: TerminalSession
    public let members: [TerminalSession]
}

/// A Team-section entry: an agent outside any worktree, or a worktree group.
public enum TeamEntry: Identifiable {
    case agent(TerminalSession)
    case worktree(WorktreeTeamGroup)

    @MainActor
    public var id: String {
        switch self {
        case .agent(let s): return s.id.uuidString
        case .worktree(let g): return "wt:" + g.path
        }
    }
}

public enum WorktreeTeamGrouping {
    /// Canonical worktree key for a session: its `worktreePath`, collapsed
    /// onto another known worktree root when it sits below one (an agent
    /// spawned with `cwd` inside a subfolder of the worktree).
    @MainActor
    public static func groupKey(for session: TerminalSession, roots: [String]) -> String? {
        guard let raw = session.worktreePath, !raw.isEmpty else { return nil }
        let path = normalize(raw)
        let ancestor = roots
            .filter { path.hasPrefix($0 + "/") }
            .max { $0.count < $1.count }
        return ancestor ?? path
    }

    public static func normalize(_ path: String) -> String {
        var p = (path as NSString).standardizingPath
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// Fold a tree-ordered agent list into Team entries. A worktree group
    /// takes the slot of its first member, so rows don't jump around when
    /// an agent joins a worktree.
    @MainActor
    public static func entries(for agents: [TerminalSession]) -> [TeamEntry] {
        let roots = Set(agents.compactMap { $0.worktreePath.map(normalize) })
        let rootList = Array(roots)
        var byKey: [String: [TerminalSession]] = [:]
        var order: [(key: String?, agent: TerminalSession)] = []
        for agent in agents {
            let key = groupKey(for: agent, roots: rootList)
            if let key { byKey[key, default: []].append(agent) }
            order.append((key, agent))
        }
        var emitted = Set<String>()
        var out: [TeamEntry] = []
        for (key, agent) in order {
            guard let key else { out.append(.agent(agent)); continue }
            guard emitted.insert(key).inserted, let all = byKey[key] else { continue }
            let leader = all.first { $0.worktreeForkedFrom != nil } ?? all[0]
            out.append(.worktree(WorktreeTeamGroup(
                path: key,
                leader: leader,
                members: all.filter { $0 !== leader }
            )))
        }
        return out
    }

    /// Distinct worktree keys in use under `root`.
    @MainActor
    public static func worktreeKeys(in root: RootProject) -> [String] {
        var all: [TerminalSession] = []
        func walk(_ list: [TerminalSession]) {
            for s in list { all.append(s); walk(s.children) }
        }
        walk(root.children)
        let rootList = Array(Set(all.compactMap { $0.worktreePath.map(normalize) }))
        var seen = Set<String>()
        return all.compactMap { groupKey(for: $0, roots: rootList) }.filter { seen.insert($0).inserted }
    }
}

extension RootProject {
    /// Body-safe read: the assigned color, else the path's stable fallback.
    public func worktreeColor(forPath path: String) -> WorktreeColor {
        let key = WorktreeTeamGrouping.normalize(path)
        return worktreeColors[key].flatMap(WorktreeColor.init(rawValue:))
            ?? WorktreeColor.fallback(forPath: key)
    }

    /// User pick from the Team row's context menu.
    public func setWorktreeColor(_ color: WorktreeColor, forPath path: String) {
        worktreeColors[WorktreeTeamGrouping.normalize(path)] = color.rawValue
    }

    /// Give every worktree in this project that has no color the least-used
    /// palette entry. Mutates `@Published` state — call from spawn / load
    /// paths, never from a view body. Returns whether anything changed.
    @discardableResult
    public func assignMissingWorktreeColors() -> Bool {
        let keys = WorktreeTeamGrouping.worktreeKeys(in: self)
        var colors = worktreeColors
        var changed = false
        for key in keys where colors[key].flatMap(WorktreeColor.init(rawValue:)) == nil {
            let inUse = keys.compactMap { colors[$0].flatMap(WorktreeColor.init(rawValue:)) }
            colors[key] = WorktreeColor.leastUsed(among: inUse).rawValue
            changed = true
        }
        if changed { worktreeColors = colors }
        return changed
    }

    /// Colors still pointing at a live worktree — what `Store.save` writes,
    /// so closed worktrees don't accumulate in `state.json`.
    public var liveWorktreeColors: [String: String] {
        let keys = Set(WorktreeTeamGrouping.worktreeKeys(in: self))
        return worktreeColors.filter { keys.contains($0.key) }
    }
}
