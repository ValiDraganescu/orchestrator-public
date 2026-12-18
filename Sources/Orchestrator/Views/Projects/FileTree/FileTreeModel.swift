import AppKit
import Foundation
import SwiftUI
import OrchestratorCodeIntel
import OrchestratorCore
import OrchestratorSyntax

/// Filesystem-backed node. Children are loaded lazily on first
/// expand — recursing eagerly into the root would hit
/// `.git`/`.build`/`node_modules` and freeze the UI on big repos.
///
/// One model instance per project. The model holds the expansion
/// state + cached children per folder path, and exposes
/// `@Published` notifications when those change so the view
/// re-renders without each row owning its own `@State`.
@MainActor
final class FileTreeModel: ObservableObject {
    /// Mutable so the owner can re-target the model via `rebind(to:)`
    /// when the project's cwd changes.
    @Published private(set) var rootPath: String

    /// Cached directory listings keyed by absolute folder path.
    /// Populated on demand by `loadChildren(of:)`.
    @Published private(set) var children: [String: [FileTreeNode]] = [:]
    /// Paths the user has expanded. The root path is implicitly
    /// always considered expanded — its children are loaded on init.
    @Published var expanded: Set<String> = []
    /// Currently-selected file path — the file the viewer shows.
    @Published var selectedPath: String? = nil {
        didSet { if let selectedPath, selectedPath != oldValue { noteRecent(selectedPath) } }
    }
    /// Rows ⌘-clicked (or ⇧-clicked) into the selection beside
    /// `selectedPath`: files for "Compare Files", files and folders for
    /// Delete. A plain click clears it. In-memory.
    @Published var extraSelection: Set<String> = []
    /// The tree's own undo stack: Delete's moves to the Trash, undone with
    /// ⌘Z while the tree has focus (`FileTreeKeyTarget`).
    let undoManager = UndoManager()
    /// Why a Delete (or its undo) left something where it was; the tree
    /// shows it in an alert.
    @Published var fileOpError: String?
    /// The tree's key view (⌘⌫, ⌘Z), which a click on a row focuses.
    weak var keyTarget: NSView?
    private let trash: FileTrash
    /// The comparison the tree's sheet shows (`CompareFilesSheet`), set by
    /// the rows' "Compare Files" / "Compare with Clipboard".
    @Published var comparison: FileComparison?
    /// New File… / New Folder…: the folder and kind the tree's name sheet
    /// (`NewItemSheet`) asks a name for.
    @Published var newItem: NewItemRequest?
    /// Files opened in this checkout, most recent first (Search
    /// Everywhere's empty state and its ranking boost). In-memory.
    private(set) var recentFiles: [String] = []
    /// A row the tree should scroll to (`reveal`); the tree clears it once
    /// it has scrolled.
    @Published private(set) var revealTarget: String?
    /// Where the open file's editor should land (`reveal(_:jump:)`).
    @Published private(set) var editorJump: EditorJump?
    /// The file whose viewer shows its diff instead of the editor: one
    /// opened from the Changes list, or toggled there in the header.
    @Published var diffPath: String?
    /// Whether to dim the folder icon when its name starts with `.`
    /// or matches a well-known build artifact. Cosmetic only — the
    /// rows are still listed per the "show everything" decision.
    let dimNoise: Bool = true
    /// Absolute paths git excludes (`.gitignore`, `.git/info/exclude`,
    /// global excludes, plus `.git` itself). Drives the red tint.
    /// Filled per listed folder by `refreshIgnored` off-main — `git`
    /// must never run on the main actor (`waitUntilExit` pumps the
    /// run loop) or from `body`.
    @Published private(set) var ignored: Set<String> = []
    /// Live while a tree view shows this model: re-lists every loaded
    /// folder whose entries change on disk (an agent writing files). Never
    /// inside a git-ignored folder (`CheckoutWatcher`): those come up to
    /// date when expanded again or with Reload from Disk.
    private var watcher: DirectoryEventStream?

    init(rootPath: String, trash: FileTrash = FileTrash()) {
        self.rootPath = rootPath
        self.trash = trash
    }

    /// Switch the model to a different project. Clears caches +
    /// expansion + selection so the view rebuilds against the new
    /// tree on next render.
    /// The selected files, in selection order: the open one, then the
    /// ⌘-clicked ones by path. Folders never count.
    var selectedFiles: [String] {
        var out: [String] = []
        if let selectedPath, !Self.isDirectory(selectedPath) { out.append(selectedPath) }
        for path in extraSelection.sorted() where !out.contains(path) && !Self.isDirectory(path) { out.append(path) }
        return out
    }

    /// Every selected row, files and folders: the open one, then the
    /// ⌘/⇧-clicked ones by path.
    var selectedPaths: [String] {
        var out: [String] = []
        if let selectedPath { out.append(selectedPath) }
        for path in extraSelection.sorted() where !out.contains(path) { out.append(path) }
        return out
    }

    /// Gives the tree the keyboard (a row was clicked), so ⌘⌫ and ⌘Z act
    /// on it instead of the terminal or editor that had it.
    func focusKeys() {
        guard let keyTarget, let window = keyTarget.window, window.firstResponder !== keyTarget else { return }
        window.makeFirstResponder(keyTarget)
    }

    // MARK: New file / folder

    /// The folder New File… / New Folder… on this row makes things in:
    /// the row itself when it's a folder, else the folder it's in.
    static func folder(for node: FileTreeNode) -> String {
        node.isDirectory ? node.path : (node.path as NSString).deletingLastPathComponent
    }

    /// Makes `name` in `folder` (`FileCreate`), shows it in the tree (a new
    /// file opens in the viewer) and registers the undo, which moves it to
    /// the Trash. Throws `FileCreate`'s message for the sheet to show.
    func create(_ kind: FileCreate.Kind, name: String, in folder: String) throws {
        guard folder == rootPath || folder.hasPrefix(rootPath + "/") else { return }
        let topmost = FileCreate.topmostNew(name: name, in: folder)
        let path = try FileCreate.create(kind, name: name, in: folder)
        relistParents(of: [topmost])
        expandToShow([path])
        if kind == .folder {
            expanded.insert(path)
            loadChildren(of: path)
        }
        extraSelection = []
        if diffPath != path { diffPath = nil }
        selectedPath = path
        revealTarget = path
        undoManager.registerUndo(withTarget: self) { tree in tree.moveToTrash([topmost]) }
        undoManager.setActionName(kind == .file ? "New File" : "New Folder")
    }

    // MARK: Delete

    /// Moves these rows to the Trash (a folder takes its contents along),
    /// forgets them in the tree and registers the undo. Only paths inside
    /// the checkout; what can't move is reported in `fileOpError`.
    func moveToTrash(_ paths: [String]) {
        let inside = paths.filter { $0.hasPrefix(rootPath + "/") }
        guard !inside.isEmpty else { return }
        let result = trash.moveToTrash(inside)
        forget(result.moved.map(\.original))
        relistParents(of: result.moved.map(\.original))
        if !result.moved.isEmpty {
            let moved = result.moved
            undoManager.registerUndo(withTarget: self) { tree in tree.restore(moved) }
            undoManager.setActionName(Self.trashActionName(count: moved.count))
        }
        report(result.failures, doing: "move to the Trash")
    }

    /// Undo of `moveToTrash`: puts the items back, and registers the redo.
    private func restore(_ moves: [FileTrash.Move]) {
        let result = trash.restore(moves)
        relistParents(of: result.moved.map(\.original))
        if !result.moved.isEmpty {
            let paths = result.moved.map(\.original)
            undoManager.registerUndo(withTarget: self) { tree in tree.moveToTrash(paths) }
            undoManager.setActionName(Self.trashActionName(count: paths.count))
        }
        report(result.failures, doing: "put back")
    }

    static func trashActionName(count: Int) -> String {
        count == 1 ? "Move to Trash" : "Move \(count) Items to Trash"
    }

    private func report(_ failures: [String], doing action: String) {
        guard !failures.isEmpty else { return }
        fileOpError = "Couldn't \(action):\n" + failures.joined(separator: "\n")
    }

    /// Drops trashed paths (and everything under them) from the selection,
    /// the open file, expansion, listings and recents.
    private func forget(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        func gone(_ path: String) -> Bool { paths.contains { path == $0 || path.hasPrefix($0 + "/") } }
        if let selectedPath, gone(selectedPath) {
            self.selectedPath = nil
            diffPath = nil
        }
        extraSelection = extraSelection.filter { !gone($0) }
        expanded = expanded.filter { !gone($0) }
        for key in children.keys where gone(key) { children[key] = nil }
        recentFiles.removeAll(where: gone)
    }

    /// Re-lists the folders these paths are (or were) in, at once rather
    /// than when the disk watcher catches up.
    private func relistParents(of paths: [String]) {
        let parents = Set(paths.map { ($0 as NSString).deletingLastPathComponent })
        for parent in parents where children[parent] != nil { loadChildren(of: parent) }
    }

    static func isDirectory(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    func rebind(to newRoot: String) {
        guard newRoot != rootPath else { return }
        let watching = watcher != nil
        stopWatching()
        rootPath = newRoot
        children = [:]
        ignored = []
        expanded = []
        selectedPath = nil
        extraSelection = []
        comparison = nil
        newItem = nil
        recentFiles = []
        undoManager.removeAllActions()
        revealTarget = nil
        editorJump = nil
        diffPath = nil
        if watching { startWatching() }
    }

    /// Follow the disk while the tree shows: re-list the loaded folders
    /// now (they may have changed while hidden), then on every change.
    /// FSEvents paths are real paths, so the root is resolved the same
    /// way to match them; events outside a loaded folder are ignored.
    func startWatching() {
        guard watcher == nil else { return }
        for path in children.keys { loadChildren(of: path) }
        let root = rootPath
        let real = (root as NSString).resolvingSymlinksInPath
        watcher = DirectoryEventStream(path: root) { [weak self] dirs, rescanAll in
            guard let self, self.rootPath == root else { return }
            let changed = real == root ? dirs : Set(dirs.map { $0.hasPrefix(real) ? root + $0.dropFirst(real.count) : $0 })
            for path in self.children.keys where rescanAll || changed.contains(path) {
                self.loadChildren(of: path)
            }
        }
    }

    func stopWatching() {
        watcher = nil
    }

    /// Reload from Disk: re-lists `folder` and every loaded folder under it
    /// (their ignored marks with them). How a git-ignored folder, which the
    /// watcher never sees inside, comes up to date while it stays open.
    func reloadFromDisk(_ folder: String) {
        let prefix = folder + "/"
        let loaded = children.keys.filter { $0 == folder || $0.hasPrefix(prefix) }.sorted()
        if loaded.isEmpty { loadChildren(of: folder) }
        for path in loaded { loadChildren(of: path) }
    }

    /// Lazily load + cache the directory listing at `path`. Re-reads
    /// from disk on every call (no caching) so the user sees fresh
    /// state after expand/collapse cycles — FileManager dir reads
    /// are cheap for normal folders. Caches only the latest call's
    /// result via `children[path] = …`.
    func loadChildren(of path: String) {
        PerfTrace.measure("filetree.list", warnMs: 30, detail: path) { listChildren(of: path) }
    }

    private func listChildren(of path: String) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: URL(fileURLWithPath: path),
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: []
        ) else {
            children[path] = []
            return
        }
        let nodes = entries.compactMap { url -> FileTreeNode? in
            // Hide kanban storage from the Files-mode tree. Post-PRD_34
            // (ADR_0008) PRDs and tasks live in the SQLite-backed
            // `KanbanStore`, not on disk — surfacing the legacy
            // `.orchestrator/prds/` and `.orchestrator/tasks/` directories
            // would pretend kanban state is a file. The legacy quarantine
            // dir (`.orchestrator/legacy/`) is also hidden by the standard
            // dotfile rule that already filters `.orchestrator/` from the
            // top-level listing.
            let name = url.lastPathComponent
            if name == "prds" || name == "tasks" {
                let parent = url.deletingLastPathComponent().lastPathComponent
                if parent == ".orchestrator" { return nil }
            }
            let resourceValues = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let isDir = resourceValues?.isDirectory ?? false
            let bytes = resourceValues?.fileSize ?? 0
            return FileTreeNode(
                path: url.path,
                name: url.lastPathComponent,
                isDirectory: isDir,
                bytes: bytes
            )
        }
        // Folders first, then files, each block alphabetised
        // case-insensitively. Standard Finder ordering.
        let sorted = nodes.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        // Unchanged listings publish nothing: the watcher re-lists on
        // every event in the folder, including file content writes.
        guard children[path] != sorted else { return }
        children[path] = sorted
        refreshIgnored(in: path, nodes: sorted)
    }

    private func markIgnored(_ paths: [String], forRoot root: String) {
        guard rootPath == root else { return }
        ignored.formUnion(paths)
    }

    func isIgnored(_ node: FileTreeNode) -> Bool {
        ignored.contains(node.path)
    }

    /// Everything under an excluded folder is excluded too, so those
    /// listings resolve without a subprocess (`node_modules` stays
    /// cheap). Otherwise one `git check-ignore` per listed folder —
    /// tracked files are never reported, matching git's own view.
    /// Folders are passed with a trailing `/` so directory-only
    /// patterns (`.build/`) match. Outside a repo git exits 128 and
    /// nothing is tinted.
    private func refreshIgnored(in path: String, nodes: [FileTreeNode]) {
        guard !nodes.isEmpty else { return }
        if ignored.contains(path) || (path as NSString).lastPathComponent == ".git" {
            ignored.formUnion(nodes.map(\.path))
            return
        }
        let root = rootPath
        let args = nodes.map { $0.isDirectory ? $0.name + "/" : $0.name }
        Task.detached(priority: .utility) { [weak self] in
            let result = Worktrees.runGit(
                args: ["-c", "core.quotePath=false", "check-ignore", "--"] + args,
                cwd: path
            )
            // 0 = some ignored, 1 = none; anything else = not a repo.
            guard result.exit == 0 else { return }
            let hits = Set(result.stdout.split(separator: "\n").map {
                String($0.hasSuffix("/") ? $0.dropLast() : $0[...])
            })
            let paths = nodes.filter { hits.contains($0.name) }.map(\.path)
            await self?.markIgnored(paths, forRoot: root)
        }
        if let git = nodes.first(where: { $0.name == ".git" }) {
            ignored.insert(git.path)
        }
    }

    /// Toggle expansion. Loads children on first expand; subsequent
    /// re-expands re-read from disk so external file additions
    /// surface without an app restart.
    func toggleExpanded(_ path: String) {
        if expanded.contains(path) {
            expanded.remove(path)
        } else {
            expanded.insert(path)
            loadChildren(of: path)
        }
    }

    /// Open `path` and show it in the tree: expand every folder above it,
    /// select it and scroll to it. `jump` places the editor (a line hit).
    func reveal(_ path: String, jump: EditorJump? = nil) {
        guard path.hasPrefix(rootPath + "/") else { return }
        expandToShow([path])
        selectedPath = path
        editorJump = jump ?? EditorJump(path: path)
        revealTarget = path
    }

    /// Expands (and loads) every folder above these files, so their rows
    /// are in the tree; selects nothing.
    func expandToShow(_ paths: [String]) {
        if children[rootPath] == nil { loadChildren(of: rootPath) }
        for path in paths where path.hasPrefix(rootPath + "/") {
            var folders: [String] = []
            var folder = (path as NSString).deletingLastPathComponent
            while folder.count > rootPath.count {
                folders.append(folder)
                folder = (folder as NSString).deletingLastPathComponent
            }
            for folder in folders.reversed() where !expanded.contains(folder) || children[folder] == nil {
                expanded.insert(folder)
                loadChildren(of: folder)
            }
        }
    }

    /// Open a place: revealed in the tree when it's in this checkout, else
    /// opened in the viewer without a tree row.
    func show(_ jump: EditorJump) {
        if jump.path.hasPrefix(rootPath + "/") {
            reveal(jump.path, jump: jump)
        } else {
            selectedPath = jump.path
            editorJump = jump
        }
    }

    /// ⌘-click / ⌘B navigation for files opened from this tree: the
    /// checkout's Search Everywhere index, and places open through
    /// `reveal` (a file outside the checkout opens without a tree row).
    var codeNavigation: CodeNavigationContext {
        if let navigationContext, navigationContext.root == rootPath { return navigationContext }
        let root = rootPath
        let context = CodeNavigationContext(
            root: root,
            listFiles: { FileIndex.load(root: root, includeIgnored: false).paths },
            open: { [weak self] jump in self?.show(jump) }
        )
        navigationContext = context
        return context
    }
    private var navigationContext: CodeNavigationContext?

    /// Completion's language servers and index for this checkout, shared
    /// with every other view of it (`CodeWorkspaces`).
    var codeIntelligence: CodeWorkspace {
        CodeWorkspaces.shared.workspace(for: rootPath)
    }

    func revealDone() {
        revealTarget = nil
    }

    private func noteRecent(_ path: String) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { return }
        recentFiles.removeAll { $0 == path }
        recentFiles.insert(path, at: 0)
        if recentFiles.count > 30 { recentFiles.removeLast() }
    }

    /// True if `name` starts with a `.` or matches a well-known
    /// build-output / dependency directory. Drives the dim styling.
    func isNoisy(_ node: FileTreeNode) -> Bool {
        guard node.isDirectory else { return false }
        if node.name.hasPrefix(".") { return true }
        switch node.name {
        case "node_modules", "Pods", "target", "dist", "build", ".build":
            return true
        default:
            return false
        }
    }

    /// Cosmetic icon + tint for a file based on extension.
    func iconInfo(for node: FileTreeNode) -> (symbol: String, color: Color) {
        Self.icon(forName: node.name, isDirectory: node.isDirectory)
    }

    static func icon(forName name: String, isDirectory: Bool) -> (symbol: String, color: Color) {
        if isDirectory {
            return ("folder.fill", Color.accentColor.opacity(0.8))
        }
        let media = Color(red: 0.65, green: 0.45, blue: 0.80)
        switch FileKind.of(path: name) {
        case .image, .svg: return ("photo", media)
        case .pdf: return ("doc.richtext", Color(red: 0.85, green: 0.40, blue: 0.40))
        case .video: return ("film", media)
        case .audio: return ("waveform", media)
        case .csv: return ("tablecells", Color(red: 0.40, green: 0.72, blue: 0.55))
        case .text, .markdown, .json: break
        }
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "swift":
            return ("swift", Color(red: 0.95, green: 0.45, blue: 0.25))
        case "md", "markdown":
            return ("doc.text", Color(red: 0.55, green: 0.65, blue: 0.85))
        case "json", "yaml", "yml", "toml":
            return ("curlybraces", Color(red: 0.60, green: 0.75, blue: 0.40))
        case "sh", "bash", "zsh":
            return ("terminal", Color(red: 0.80, green: 0.70, blue: 0.35))
        case "txt", "log":
            return ("doc.plaintext", .secondary)
        default:
            return ("doc", .secondary)
        }
    }
}

/// A pending New File… / New Folder…: what to make, and where.
struct NewItemRequest: Identifiable, Equatable {
    let id = UUID()
    let kind: FileCreate.Kind
    /// Absolute path of the folder it goes in.
    let folder: String
}

/// One filesystem entry surfaced by `FileTreeModel`. Hashable so it
/// can drive `ForEach` directly.
struct FileTreeNode: Identifiable, Hashable {
    /// Absolute path on disk. Used as identity AND as the URL for
    /// drag-to-terminal (SwiftTerm's `LocalProcessTerminalView`
    /// already accepts `.fileURL` drops and shell-quotes them on
    /// paste, so the row just needs to expose a real `URL`).
    let path: String
    let name: String
    let isDirectory: Bool
    let bytes: Int

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
}
