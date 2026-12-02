import Foundation

/// Starred projects: one-click chips in the window toolbar
/// (`StarredProjectsStrip`) and ⌃1…⌃9. Strip order is star order;
/// dragging a chip reorders it (`setStarOrder`).
extension TerminalStore {
    /// Starred projects that still exist, in strip order.
    public var starredRoots: [RootProject] {
        starredProjectIDs.compactMap { findRoot($0) }
    }

    public func isStarred(_ id: RootProject.ID) -> Bool {
        starredProjectIDs.contains(id)
    }

    /// Star (appended to the strip) or unstar.
    public func setStarred(_ id: RootProject.ID, _ starred: Bool) {
        var ids = starredProjectIDs
        if starred {
            guard !ids.contains(id) else { return }
            ids.append(id)
        } else {
            ids.removeAll { $0 == id }
        }
        commitStars(ids)
    }

    /// The strip's new order after a drag. Ids that aren't starred are
    /// ignored; starred ones missing from `ids` keep their place at the end.
    public func setStarOrder(_ ids: [RootProject.ID]) {
        let starred = Set(starredProjectIDs)
        var order = ids.filter { starred.contains($0) }
        order += starredProjectIDs.filter { !order.contains($0) }
        commitStars(order)
    }

    private func commitStars(_ ids: [UUID]) {
        guard ids != starredProjectIDs else { return }
        starredProjectIDs = ids
        scheduleSave()
    }
}
