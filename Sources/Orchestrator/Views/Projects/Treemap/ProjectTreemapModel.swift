import Foundation
import OrchestratorCore
import SwiftUI

/// What the pointer is over: which node, and where the pointer was when
/// it got there (canvas coordinates, used to place the tooltip).
///
/// The node is identified by its root-relative path rather than by
/// reference so that a rescan — which builds a brand new tree — doesn't
/// leave the hover pointing at a node that is no longer in it.
struct TreemapHover: Equatable {
    let nodePath: String
    let point: CGPoint

    /// Depth of the tile that was hit: 0 is the zoom root, whose tile spans
    /// the whole canvas and is therefore hit over padding too. The context
    /// menu uses this to tell "over a real tile" from "over the background"
    /// (`TreemapLayout.menuNode`); the tooltip ignores it and keeps
    /// describing whatever the pointer is over.
    let depth: Int
}

/// Per-project treemap state: the scanned tree, the zoom root, the scan
/// status, and the one `TreemapScanner` that owns the (mtime, size) cache
/// making a refresh a `stat` per file instead of a read.
///
/// Lives as long as the app does (`TreemapStore` keeps it forever), so
/// switching project and toggling the pane off and on never throws the
/// cache away.
///
/// Render-cycle safety (CLAUDE.md): nothing here is called from a view
/// body. `refresh()` is invoked from `.onAppear`, `.onChange(of: root.id)`
/// and the Refresh button only, and the work it does — git via
/// `TreemapScanner.listUniverse`, the reads — happens inside a
/// `Task.detached`, never on the main actor.
@MainActor
final class ProjectTreemapModel: ObservableObject {

    /// What the header and the content area report about the last scan.
    enum Status: Equatable {
        /// A scan finished: this many files, this many lines.
        case idle(files: Int, lines: Int)
        /// A scan is in flight. The previous `tree` (if any) stays on
        /// screen — this is a status, not a teardown.
        case scanning
        /// The project root could not be read at all.
        case unreadable(path: String)
    }

    /// Absolute path of the project root the treemap draws.
    let rootPath: String

    /// Display name of the project — the breadcrumb root and the empty
    /// state both name it.
    let projectName: String

    /// The last completed scan. Kept across a rescan so a refresh never
    /// flashes an empty pane; only ever assigned a non-nil value.
    @Published private(set) var tree: TreemapNode?

    /// Root-relative path the canvas is zoomed into; "" is the project
    /// root. Exists now so the canvas task only has to add behaviour.
    @Published private(set) var zoomPath: String = ""

    /// What the pointer is over, or nil. Written from the canvas's
    /// `onContinuousHover` callback — an event closure, not a body.
    @Published var hover: TreemapHover?

    @Published private(set) var status: Status = .scanning

    /// Where the in-flight scan is; nil when no scan is running. Updated at
    /// most every 100ms so a 20k-file project doesn't whip the view.
    @Published private(set) var progress: TreemapScanProgress?
    private var progressPublishedAt: TimeInterval = 0

    /// True when the scan produced a tree with zero lines — everything was
    /// excluded or binary. Drives the empty state.
    @Published private(set) var isEmpty: Bool = false

    /// One scanner per project: it owns the file-record cache.
    private let scanner: TreemapScanner

    /// A scan is currently running in a detached task.
    private var isScanning = false

    /// A refresh was asked for while one was already running. Coalesced:
    /// at most one extra scan runs after the current one, however many
    /// times Refresh was pressed.
    private var pendingRefresh = false

    init(rootPath: String, projectName: String) {
        self.rootPath = rootPath
        self.projectName = projectName
        self.scanner = TreemapScanner(rootPath: rootPath)
    }

    /// The node the canvas lays out: the node at `zoomPath`, or the tree
    /// root when that path no longer resolves (a rescan can delete the
    /// folder we were looking at). Nil only before the first scan lands.
    var zoomRoot: TreemapNode? {
        guard let tree else { return nil }
        return tree.node(atPath: zoomPath) ?? tree
    }

    /// Move the zoom root to a root-relative path.
    ///
    /// Paths that don't resolve to a *folder* in the current tree are
    /// ignored: zooming into a file would draw an empty canvas with no way
    /// back except the breadcrumb, and a stale path from a click that
    /// raced a rescan should do nothing at all.
    func zoom(to path: String) {
        guard zoomPath != path else { return }
        guard path.isEmpty || tree?.node(atPath: path)?.isDir == true else { return }
        zoomPath = path
        hover = nil
    }

    /// Zoom out one level. At the root this is a no-op — the treemap has no
    /// level above the project, and Escape there must not do anything else
    /// either (it never closes the pane).
    func zoomOut() {
        let parent = TreemapZoomPath.parent(zoomPath)
        guard parent != zoomPath else { return }
        zoomPath = parent
        hover = nil
    }

    /// Rescan the project off the main actor.
    ///
    /// Called from `.onAppear`, `.onChange(of: root.id)` and the Refresh
    /// button — never from a body. A second call while a scan is in flight
    /// does not start a parallel scan: it sets `pendingRefresh`, and the
    /// running scan re-runs once when it lands.
    func refresh() {
        guard !isScanning else {
            pendingRefresh = true
            return
        }
        isScanning = true
        status = .scanning
        progress = .listing
        progressPublishedAt = 0

        let root = rootPath
        let scanner = self.scanner
        Task.detached(priority: .userInitiated) {
            // Both of these touch the filesystem (and `listUniverse` spawns
            // git) — that is exactly why this is a detached task.
            _ = TreemapExclusions.ensureGlobalFile()
            let exclusions = TreemapExclusions.load(projectRoot: root)
            // One universe listing per scan: `scan` does its own, so asking
            // `listUniverse` again here purely to test readability would
            // spawn git twice. `FileManager` answers the same question for
            // free.
            var isDir: ObjCBool = false
            let readable = FileManager.default
                .fileExists(atPath: root, isDirectory: &isDir) && isDir.boolValue
            let result = await scanner.scan(exclusions: exclusions) { step in
                Task { @MainActor in self.report(step) }
            }
            await MainActor.run {
                self.apply(result: result, readable: readable)
            }
        }
    }

    /// Fold a finished scan into the published state. Separated from
    /// `refresh()` so the state machine is readable in one place: on an
    /// unreadable root the previous tree is left alone, and a coalesced
    /// refresh is started after the assignment, not before.
    /// Throttled publish of the scanner's progress. A phase change always
    /// lands; within `.reading` only one update per 100ms does.
    private func report(_ step: TreemapScanProgress) {
        guard isScanning else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if case .reading = step, case .reading = progress,
           now - progressPublishedAt < 0.1 {
            return
        }
        progress = step
        progressPublishedAt = now
    }

    private func apply(result: TreemapScanResult, readable: Bool) {
        isScanning = false
        progress = nil
        if readable {
            tree = result.root
            // A rescan builds a new tree: keep the zoom where the user put
            // it if that folder is still there, otherwise fall back to the
            // project root rather than drawing nothing.
            if result.root.node(atPath: zoomPath)?.isDir != true {
                zoomPath = ""
            }
            hover = nil
            isEmpty = result.root.lines == 0
            status = .idle(files: result.fileCount, lines: result.totalLines)
        } else {
            // Keep whatever tree we had; the root just went away.
            isEmpty = false
            status = .unreadable(path: rootPath)
        }
        if pendingRefresh {
            pendingRefresh = false
            refresh()
        }
    }
}

/// Owns one `ProjectTreemapModel` per project, keyed by `RootProject.ID`.
///
/// Deliberately NOT an `ObservableObject`: it publishes nothing, so holding
/// it as a plain `let` on `AppState` means resolving a model never
/// invalidates a view. `model(for:)` creates on first use and keeps the
/// instance forever, which is what makes the scanner cache survive project
/// switches and pane toggles.
///
/// `model(for:)` mutates the dictionary, so it must be called from an
/// effect hook (`.onAppear` / `.task`), never from a view body — see
/// `ProjectTreemapPane.resolveModel()`.
@MainActor
final class TreemapStore {
    private var models: [RootProject.ID: ProjectTreemapModel] = [:]

    init() {}

    func model(for root: RootProject) -> ProjectTreemapModel {
        if let existing = models[root.id] { return existing }
        let model = ProjectTreemapModel(rootPath: root.cwd, projectName: root.displayTitle)
        models[root.id] = model
        return model
    }

    /// Already-created model for a root, or nil. Creation-free, so it is
    /// safe to read from a body.
    func existingModel(for root: RootProject) -> ProjectTreemapModel? {
        models[root.id]
    }
}
