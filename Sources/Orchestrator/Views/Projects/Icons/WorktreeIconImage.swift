import AppKit
import SwiftUI
import OrchestratorCore

/// The generated icons as SwiftUI images, decoded once per icon id.
/// Body-safe: a dictionary read, plus one small file read the first time
/// an icon is shown.
@MainActor
enum WorktreeIconImage {
    private static var cache: [String: NSImage] = [:]

    /// The worktree's icon, or nil while it has none (generation pending,
    /// failed, or `claude` missing): the caller keeps the branch symbol.
    static func image(forPath path: String) -> Image? {
        let service = WorktreeIconService.shared
        guard let id = service.iconID(forPath: path) else { return nil }
        if let cached = cache[id] { return Image(nsImage: cached) }
        guard let image = NSImage(contentsOfFile: service.svgPath(for: id)) else { return nil }
        image.isTemplate = true
        cache[id] = image
        return Image(nsImage: image)
    }

    /// Tooltip line: what the icon depicts and how often it was reused.
    static func help(forPath path: String) -> String? {
        guard let icon = WorktreeIconService.shared.icon(forPath: path) else { return nil }
        let reused = icon.reuseCount > 0 ? " (shared by \(icon.reuseCount + 1) worktrees)" : ""
        return "Icon: \(icon.description)\(reused)"
    }
}
