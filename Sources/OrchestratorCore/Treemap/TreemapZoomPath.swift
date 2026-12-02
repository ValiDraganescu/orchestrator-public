import Foundation

/// Arithmetic on the treemap's zoom path — a `/`-separated, root-relative
/// path where `""` is the project root.
///
/// Pure string work on purpose: the model's zoom rules (which crumbs exist,
/// what "one level out" means) are the part worth regressing, and keeping
/// them out of the `@MainActor` model means a test needs neither a window
/// nor a scanned tree.
public enum TreemapZoomPath {

    /// The path's components, in order. `""` → `[]`.
    public static func components(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    /// One level out: drops the last component. `""` stays `""` — the root
    /// is the floor, so Escape there is a no-op rather than an error.
    public static func parent(_ path: String) -> String {
        var parts = components(path)
        guard !parts.isEmpty else { return "" }
        parts.removeLast()
        return parts.joined(separator: "/")
    }

    /// The breadcrumb trail for `path`: the prefix path of every component,
    /// shallowest first, excluding the root itself (the root crumb is the
    /// project name, which this type knows nothing about).
    ///
    /// `"a/b/c"` → `["a", "a/b", "a/b/c"]`.
    public static func crumbs(_ path: String) -> [String] {
        var prefixes: [String] = []
        var current = ""
        for component in components(path) {
            current = current.isEmpty ? component : current + "/" + component
            prefixes.append(current)
        }
        return prefixes
    }
}
