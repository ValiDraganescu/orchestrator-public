import Foundation

/// The user's order of the bottom tab strip, as `AppTab` raw values
/// (persisted in `UserDefaults` `appTabOrder`). ⌘1…⌘9 follow it.
public enum AppTabOrder {
    /// `saved` cleaned against the tabs this build has: unknown and
    /// duplicate ids dropped, tabs it doesn't mention (new in this build)
    /// appended in their default order.
    public static func normalized(saved: [String], all: [String]) -> [String] {
        let known = Set(all)
        var seen = Set<String>()
        var order = saved.filter { known.contains($0) && seen.insert($0).inserted }
        order += all.filter { !seen.contains($0) }
        return order
    }

    /// `order` with `id` moved so it ends up at `index` (clamped).
    public static func moving(_ id: String, to index: Int, in order: [String]) -> [String] {
        guard let from = order.firstIndex(of: id) else { return order }
        var result = order
        result.remove(at: from)
        result.insert(id, at: max(0, min(index, result.count)))
        return result
    }
}
