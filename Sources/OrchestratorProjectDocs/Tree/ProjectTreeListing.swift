import Foundation

/// What the Project tree page shows for a filter: the groups and their pages as ONE flat array
/// of rows, so the list can be lazy. Pure; cheap enough to make whenever the filter changes.
public struct ProjectTreeListing: Sendable, Equatable {
    public struct GroupRow: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public let host: String
        /// 0 for an entry point, 1 for a group inside it, …
        public let depth: Int
        /// Pages listed under it now (its own and its groups'), and all of them.
        public let shown: Int
        public let total: Int
        public let isOpen: Bool
    }

    public struct PageRow: Sendable, Equatable, Identifiable {
        public let page: ProjectTreeRoute
        /// The depth of the group it belongs to.
        public let depth: Int
        public var id: String { page.id }
    }

    public enum Row: Sendable, Equatable, Identifiable {
        case group(GroupRow)
        case page(PageRow)

        public var id: String {
            switch self {
            case .group(let row): return "g:" + row.id
            case .page(let row): return "p:" + row.id
            }
        }
    }

    public let rows: [Row]
    /// Pages that pass the filter (whether their group is open or not), and all pages.
    public let shownPages: Int
    public let totalPages: Int
    public let entryPoints: Int

    /// - `query`: narrows the pages; with one, every group that has a hit is open and the
    ///   others are left out.
    /// - `toggled`: the groups the operator opened or closed against their default
    ///   (`ProjectTreeGroup.startsCollapsed`).
    public static func make(_ tree: ProjectTree, query: String = "", toggled: Set<String> = []) -> ProjectTreeListing {
        let q = normalized(query)
        var rows: [Row] = []
        func count(_ group: ProjectTreeGroup) -> Int {
            group.pages.filter { matches($0, q) }.count + group.groups.reduce(0) { $0 + count($1) }
        }
        func add(_ group: ProjectTreeGroup, depth: Int) {
            let shown = count(group)
            if !q.isEmpty, shown == 0 { return }
            let isOpen = !q.isEmpty || (group.startsCollapsed == toggled.contains(group.id))
            rows.append(.group(GroupRow(id: group.id, name: group.name, host: group.host, depth: depth,
                                        shown: shown, total: group.pageCount, isOpen: isOpen)))
            guard isOpen else { return }
            for page in group.pages where matches(page, q) { rows.append(.page(PageRow(page: page, depth: depth))) }
            for inner in group.groups { add(inner, depth: depth + 1) }
        }
        var shown = 0
        for entry in tree.entries {
            shown += count(entry)
            add(entry, depth: 0)
        }
        return ProjectTreeListing(rows: rows, shownPages: shown, totalPages: tree.pageCount, entryPoints: tree.entries.count)
    }

    /// Every page that passes the filter with the group it is in (`Site ▸ Files and endpoints`),
    /// in tree order.
    public static func pages(_ tree: ProjectTree, query: String = "") -> [(group: String, page: ProjectTreeRoute)] {
        let q = normalized(query)
        var out: [(String, ProjectTreeRoute)] = []
        func add(_ group: ProjectTreeGroup, trail: String) {
            for page in group.pages where matches(page, q) { out.append((trail, page)) }
            for inner in group.groups { add(inner, trail: "\(trail) ▸ \(inner.name)") }
        }
        for entry in tree.entries { add(entry, trail: entry.name) }
        return out
    }

    /// The groups to mark as toggled so that every group is open (or every group folded).
    public static func toggledGroups(_ tree: ProjectTree, allOpen: Bool) -> Set<String> {
        Set(tree.allGroups.filter { $0.startsCollapsed == allOpen }.map(\.id))
    }

    /// Whether the text narrows nothing.
    public static func isUnfiltered(_ query: String) -> Bool { normalized(query).isEmpty }

    static func normalized(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The web app's filter (the path, or a feature's id or title, contains the text), plus the
    /// source file. An empty filter passes every page.
    static func matches(_ page: ProjectTreeRoute, _ q: String) -> Bool {
        if q.isEmpty { return true }
        if page.path.lowercased().contains(q) { return true }
        if let file = page.file, file.lowercased().contains(q) { return true }
        return page.features.contains { $0.id.lowercased().contains(q) || $0.title.lowercased().contains(q) }
    }
}
