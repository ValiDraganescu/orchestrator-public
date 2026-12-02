import AppKit
import OrchestratorCore
import SwiftUI

/// Contents of the treemap's right-click menu: one set of items for a folder
/// tile, another for a file tile.
///
/// Why the node arrives as a parameter rather than being hit-tested here:
/// SwiftUI's `.contextMenu` on a `Canvas` gets no pointer location, so the
/// canvas records the pointer's node in `model.hover` (from
/// `onContinuousHover`) and this view reads it at menu-open time. `node` is
/// therefore optional — over padding, or over the zoom root itself, there is
/// nothing to act on and the menu renders `EmptyView` (macOS then shows no
/// menu at all).
///
/// Render-cycle safety (CLAUDE.md): every store mutation, `NSWorkspace` call
/// and pasteboard write below sits inside a `Button` action closure. `body`
/// only reads the node to decide which items to offer.
struct TreemapContextMenu: View {

    /// The tile the pointer was over when the menu opened, or nil.
    let node: TreemapNode?

    /// The project the treemap is drawing — the parent for any terminal the
    /// menu spawns.
    @ObservedObject var root: RootProject

    @ObservedObject var model: ProjectTreemapModel

    /// Shows the pane's toast. Used by Copy Relative Path, which otherwise
    /// gives the user no sign that anything happened.
    var showToast: (String) -> Void

    @EnvironmentObject private var store: TerminalStore

    var body: some View {
        if let node {
            if node.isDir {
                folderItems(node)
            } else {
                fileItems(node)
            }
        }
    }

    // MARK: - Items

    @ViewBuilder
    private func folderItems(_ node: TreemapNode) -> some View {
        let absolute = absolutePath(of: node)
        // Both spawns keep the store's default selection behaviour and
        // deliberately leave `state.treemapVisible` alone: the operator stays
        // on the treemap and picks the new terminal up in the sidebar.
        Button("Open Terminal Here") {
            store.addChild(ofRoot: root, initialCwd: absolute)
        }
        Button("New Claude Here") {
            TeamSpawner.spawn(.init(AgentLaunchRecentsStore.shared.quickStart(.claude), cwd: absolute),
                              in: root, store: store)
        }
        Divider()
        Button("Reveal in Finder") {
            OpenInEditors.openInFinder(absolute)
        }
    }

    @ViewBuilder
    private func fileItems(_ node: TreemapNode) -> some View {
        let absolute = absolutePath(of: node)
        // `activateFileViewerSelecting` rather than `openInFinder` for files:
        // it selects the file in a Finder window, where opening it would
        // launch whatever app owns the extension — a right-click must never
        // do that by surprise. Folders keep `openInFinder`, which opens them
        // in Finder as expected.
        Button("Reveal in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: absolute)])
        }
        Button("Copy Relative Path") {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(node.path, forType: .string)
            showToast("Copied \(node.path)")
        }
    }

    // MARK: - Paths

    /// `node.path` is root-relative (`""` for the root); the actions all need
    /// the absolute path on disk.
    private func absolutePath(of node: TreemapNode) -> String {
        (model.rootPath as NSString).appendingPathComponent(node.path)
    }
}
