import Foundation

/// A feature whose docs mention a page's path.
public struct ProjectTreeFeature: Sendable, Equatable, Hashable, Identifiable {
    /// The feature folder's name.
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// One page of the project: a route a person (or a client) can open.
public struct ProjectTreeRoute: Sendable, Equatable, Identifiable {
    /// Unique in the tree: the group's id and the path.
    public let id: String
    /// The route inside its entry point: `/sites/[id]/pages`; `/` for the entry point's own page.
    public let path: String
    /// The source file, relative to the main checkout; nil when the module names none.
    public let file: String?
    /// The features whose docs mention `path`, newest first.
    public var features: [ProjectTreeFeature]

    public init(id: String, path: String, file: String?, features: [ProjectTreeFeature] = []) {
        self.id = id
        self.path = path
        self.file = file
        self.features = features
    }
}

/// An entry point of the project (`Manager`, `Site`), or a group inside one (`Files and endpoints`).
public struct ProjectTreeGroup: Sendable, Equatable, Identifiable {
    /// Unique in the tree: the names from the entry point down, joined by `/`.
    public let id: String
    public let name: String
    /// Where the entry point is served (`manager.<installation domain>`); empty for none.
    public let host: String
    /// The module asked for it to start folded.
    public let startsCollapsed: Bool
    /// The group's own pages, in the module's order (sorted by path).
    public var pages: [ProjectTreeRoute]
    /// The groups inside it.
    public var groups: [ProjectTreeGroup]

    public init(id: String, name: String, host: String = "", startsCollapsed: Bool = false,
                pages: [ProjectTreeRoute] = [], groups: [ProjectTreeGroup] = []) {
        self.id = id
        self.name = name
        self.host = host
        self.startsCollapsed = startsCollapsed
        self.pages = pages
        self.groups = groups
    }

    /// Its pages and those of every group inside it.
    public var pageCount: Int { pages.count + groups.reduce(0) { $0 + $1.pageCount } }
}

/// Every page of a project by entry point, as its `tree` module lists them, with the features
/// whose docs mention each page.
public struct ProjectTree: Sendable, Equatable {
    /// The module, relative to the main checkout (`scripts/project-routes.mjs`).
    public let module: String
    public var entries: [ProjectTreeGroup]

    public init(module: String, entries: [ProjectTreeGroup]) {
        self.module = module
        self.entries = entries
    }

    public var pageCount: Int { entries.reduce(0) { $0 + $1.pageCount } }

    /// Every group, entry points first-to-last, each before the groups inside it.
    public var allGroups: [ProjectTreeGroup] {
        var out: [ProjectTreeGroup] = []
        func walk(_ group: ProjectTreeGroup) {
            out.append(group)
            group.groups.forEach(walk)
        }
        entries.forEach(walk)
        return out
    }

    /// The same tree with each page's features filled in.
    public func tagged(_ mentions: ProjectTreeMentions) -> ProjectTree {
        func tag(_ group: ProjectTreeGroup) -> ProjectTreeGroup {
            var group = group
            group.pages = group.pages.map { page in
                var page = page
                page.features = mentions.features(mentioning: page.path)
                return page
            }
            group.groups = group.groups.map(tag)
            return group
        }
        return ProjectTree(module: module, entries: entries.map(tag))
    }
}

// MARK: - What the module returns

/// A node as the runner writes it: the web app's `tree(name, host, routes)` shape.
struct ProjectTreeNode: Decodable {
    var name: String?
    var host: String?
    var seg: String?
    var path: String?
    var page: Bool?
    var file: String?
    var group: Bool?
    var collapsed: Bool?
    var children: [ProjectTreeNode]?
}

extension ProjectTree {
    /// The entry points of a module's answer. Segments that are not pages (`/sites` when only
    /// `/sites/[id]` is one) are dropped: the pages keep their full path.
    static func make(module: String, nodes: [ProjectTreeNode]) -> ProjectTree {
        var taken: Set<String> = []
        func unique(_ id: String) -> String {
            var candidate = id
            var n = 2
            while !taken.insert(candidate).inserted {
                candidate = "\(id) (\(n))"
                n += 1
            }
            return candidate
        }
        func group(_ node: ProjectTreeNode, parent: String?) -> ProjectTreeGroup {
            let name = node.name ?? node.seg ?? "Pages"
            let id = unique(parent.map { "\($0)/\(name)" } ?? name)
            var out = ProjectTreeGroup(id: id, name: name, host: node.host ?? "", startsCollapsed: node.collapsed ?? false)
            var paths: Set<String> = []
            func add(_ path: String, _ file: String?) {
                // A module that lists a path twice keeps the first.
                guard paths.insert(path).inserted else { return }
                out.pages.append(ProjectTreeRoute(id: "\(id)\u{1F}\(path)", path: path, file: file.flatMap { $0.isEmpty ? nil : $0 }))
            }
            if node.page == true { add("/", node.file) }
            func walk(_ children: [ProjectTreeNode]) {
                for child in children {
                    if child.group == true {
                        out.groups.append(group(child, parent: id))
                        continue
                    }
                    if child.page == true, let path = child.path, !path.isEmpty { add(path, child.file) }
                    walk(child.children ?? [])
                }
            }
            walk(node.children ?? [])
            return out
        }
        return ProjectTree(module: module, entries: nodes.map { group($0, parent: nil) })
    }
}
