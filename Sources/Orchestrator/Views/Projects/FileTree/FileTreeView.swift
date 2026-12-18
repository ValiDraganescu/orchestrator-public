import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// Classic indented file tree (the winning prototype variant)
/// backed by real disk via `FileTreeModel`. Mounted in the project
/// sidebar when the Workspace↔Files toggle is on Files.
///
/// Behaviour:
///   • Click folder → expand/collapse (lazy children load).
///   • Click file → set selection; `ProjectContentPane` shows the file
///     in the content pane, in place of the terminal.
///   • Drag any row → the underlying `TerminalHostView` accepts
///     `.fileURL` drops natively (shell-quotes the path on paste),
///     so dropping onto a currently-displayed terminal works
///     without any SwiftUI-side wiring.
///   • ⌘-click a row → add it to the selection (or take it out); ⇧-click
///     → select the rows from the selected one to it; a plain click selects
///     just that row. A click gives the tree the keyboard
///     (`FileTreeKeyTarget`).
///   • ↑ / ↓ → the row above / below (a file opens); → opens a folder,
///     then steps into it; ← closes a folder, else goes to the folder the
///     row is in (`FileTreeModel.navigate`).
///   • ⌘⌫ or right-click ▸ Delete → the selected rows (or the clicked one,
///     if it isn't selected) go to the Trash; ⌘Z puts them back.
///   • Right-click a row (or the empty space under the rows) → New File… /
///     New Folder… in that folder (a file row: the folder it's in; the
///     empty space: the checkout's root). `NewItemSheet` asks the name,
///     hoisted here on `model.newItem`; ⌘Z moves the new item to the Trash.
///   • Right-click → Reveal in Finder, Copy Path, Open With, Compare
///     Files (two files selected), Compare with Clipboard. A comparison
///     opens `CompareFilesSheet`, hoisted here on `model.comparison`.
///
/// Also the Pull Requests workspace's file column: there the marks are the
/// PR's changed files (`marks`), `onlyMarked` narrows the tree to them, and
/// `onOpenFile` opens a file in the review's diff pane instead.
struct FileTreeView: View {
    @ObservedObject var model: FileTreeModel
    /// Git marks (status letter on changed files, `+/−` rollups on their
    /// folders) from the checkout's pending changes; nil where the tree
    /// isn't a project checkout.
    var changes: GitChangesModel? = nil
    /// Fixed marks, when `changes` is nil.
    var marks: GitMarks? = nil
    /// Only the marked files and the folders holding them.
    var onlyMarked = false
    /// Changing the checkout's files: New File… / New Folder…, Delete
    /// (⌘⌫, the menu item) and their undo. Off in the Pull Requests
    /// workspace.
    var allowsDelete = true
    /// Opening a file; nil = the project viewer (`selectedPath`).
    var onOpenFile: ((String) -> Void)? = nil
    @AppStorage(FileTreeFilter.showHiddenKey) private var showHidden = true
    @AppStorage(FileTreeFilter.showIgnoredKey) private var showIgnored = true

    var body: some View {
        Group {
            if let changes {
                MarkedFileTree(model: model, changes: changes, options: options)
            } else {
                FileTreeRows(model: model, marks: marks ?? GitMarks(), options: options)
            }
        }
        .sheet(item: $model.comparison) { comparison in
            CompareFilesSheet(comparison: comparison) { model.comparison = nil }
        }
        .sheet(item: $model.newItem) { request in
            NewItemSheet(request: request, root: model.rootPath) { name in
                try model.create(request.kind, name: name, in: request.folder)
            } onDone: { model.newItem = nil }
        }
        .alert("Delete", isPresented: Binding(
            get: { model.fileOpError != nil },
            set: { if !$0 { model.fileOpError = nil } }
        )) {
            Button("OK") { model.fileOpError = nil }
        } message: {
            Text(model.fileOpError ?? "")
        }
        // Keyed on the model, not `onAppear`: picking another checkout
        // hands this same view a different model, which must load and
        // follow the disk too (and the old one stop).
        .task(id: ObjectIdentifier(model)) {
            let tree = model
            tree.loadChildren(of: tree.rootPath)
            tree.startWatching()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
            }
            tree.stopWatching()
        }
    }
}

/// Observes the git model so a refresh re-renders the rows with new marks.
private struct MarkedFileTree: View {
    @ObservedObject var model: FileTreeModel
    @ObservedObject var changes: GitChangesModel
    let options: FileTreeOptions

    var body: some View {
        FileTreeRows(model: model, marks: GitMarks(files: changes.fileMarks, folders: changes.folderMarks), options: options)
    }
}

/// How a tree's rows behave, passed down with them.
struct FileTreeOptions {
    var onlyMarked = false
    var onOpenFile: ((String) -> Void)?
    var allowsDelete = true
    /// Dot files and folders (`FileTreeFilter`).
    var showHidden = true
    /// What git ignores.
    var showIgnored = true

    @MainActor
    func shows(_ node: FileTreeNode, marks: GitMarks, model: FileTreeModel) -> Bool {
        if onlyMarked, marks.mark(for: node) == nil { return false }
        if showHidden, showIgnored { return true }
        // The selected row and the folders above it always show: opening
        // a hidden file (Search Everywhere) never loses its row.
        if let selected = model.selectedPath, selected == node.path || selected.hasPrefix(node.path + "/") { return true }
        if !showHidden, node.name.hasPrefix(".") { return false }
        if !showIgnored, model.isIgnored(node) { return false }
        return true
    }
}

extension FileTreeView {
    /// Fixed marks (a pull request's files) are never filtered: a changed
    /// dot file is part of the review.
    fileprivate var options: FileTreeOptions {
        FileTreeOptions(
            onlyMarked: onlyMarked, onOpenFile: onOpenFile, allowsDelete: allowsDelete,
            showHidden: showHidden || marks != nil, showIgnored: showIgnored || marks != nil)
    }
}

private struct FileTreeRows: View {
    @ObservedObject var model: FileTreeModel
    let marks: GitMarks
    let options: FileTreeOptions

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // One flat lazy list of the visible rows (expanded folders'
                // children inline), so only the rows on screen are built,
                // laid out and measured; a recursive row-with-children view
                // made every expanded row part of every layout pass.
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(FileTreeOptions.visibleRows(model: model, marks: marks, options: options), id: \.node.path) { row in
                        FileTreeRow(node: row.node, depth: row.depth, model: model, marks: marks, options: options)
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 46)
                // The empty space under the rows: new items at the root.
                if options.allowsDelete {
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: 200)
                        .contentShape(Rectangle())
                        .contextMenu {
                            NewItemMenuItems(model: model, folder: model.rootPath)
                            Divider()
                            Button("Reload from Disk") { model.reloadFromDisk(model.rootPath) }
                            Divider()
                            FileTreeFilterToggles()
                        }
                }
            }
            .background {
                FileTreeKeyTarget(model: model, allowsDelete: options.allowsDelete) { move in
                    let rows = FileTreeOptions.visibleRows(model: model, marks: marks, options: options).map(\.node)
                    // No anchor: the list moves only as far as it has to.
                    if let show = model.navigate(move, rows: rows, onOpenFile: options.onOpenFile) {
                        proxy.scrollTo(show)
                    }
                }
            }
            // Search Everywhere revealed a file: scroll its row to the
            // middle. `initial`: the tree may only just have been shown.
            .onChange(of: model.revealTarget, initial: true) { _, target in
                guard let target else { return }
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .center) }
                    model.revealDone()
                }
            }
        }
    }
}

extension FileTreeOptions {
    struct VisibleRow {
        let node: FileTreeNode
        let depth: Int
    }

    /// The rows on screen in order: each listed folder's children follow
    /// it while it's expanded, at one more level of indent.
    @MainActor
    static func visibleRows(model: FileTreeModel, marks: GitMarks, options: FileTreeOptions) -> [VisibleRow] {
        var rows: [VisibleRow] = []
        func append(_ path: String, depth: Int) {
            for node in model.children[path] ?? [] where options.shows(node, marks: marks, model: model) {
                rows.append(VisibleRow(node: node, depth: depth))
                if node.isDirectory, model.expanded.contains(node.path) {
                    append(node.path, depth: depth + 1)
                }
            }
        }
        append(model.rootPath, depth: 0)
        return rows
    }
}

/// One file/folder row; its children are rows of their own in
/// `FileTreeRows.visibleRows`.
private struct FileTreeRow: View {
    let node: FileTreeNode
    let depth: Int
    @ObservedObject var model: FileTreeModel
    let marks: GitMarks
    let options: FileTreeOptions

    var body: some View {
        let mark = marks.mark(for: node)
        let isOpen = model.expanded.contains(node.path)
        let isSelected = model.selectedPath == node.path || model.extraSelection.contains(node.path)
        let isNoisy = model.isNoisy(node)
        let isIgnored = model.isIgnored(node)
        let icon = model.iconInfo(for: node)
        // Deepened in light mode so it reads on the glass sidebar.
        let ignoredTint = Color(red: 0.92, green: 0.34, blue: 0.32).asText

        Button(action: tap) {
            HStack(spacing: 4) {
                indentGutter
                chevron(isOpen: isOpen, isSelected: isSelected)
                Image(systemName: icon.symbol)
                    .scaledFont(.system(size: 11))
                    .frame(width: 14)
                    .foregroundStyle(isSelected ? Color.white : (isIgnored ? ignoredTint : icon.color))
                    .opacity(isNoisy && !isIgnored && !isSelected ? 0.7 : 1.0)
                Text(node.name)
                    .scaledFont(.system(
                        size: 12,
                        weight: isSelected ? .semibold : .regular,
                        design: node.isDirectory ? .default : .monospaced
                    ))
                    .foregroundStyle(isSelected
                        ? Color.white
                        : (isIgnored ? ignoredTint.opacity(0.9)
                            : (mark.map { GitColors.color(for: $0.kind) } ?? (isNoisy ? AppShellTokens.secondaryInk : Color.primary))))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if let badge = marks.badges[node.path], badge > 0 {
                    Text("\(badge)")
                        .scaledFont(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(GitColors.modified.opacity(isSelected ? 0.5 : 0.25)))
                        .help(marks.badgeHelp)
                }
                if let mark {
                    LineCounts(added: mark.added, deleted: mark.deleted, onAccent: isSelected)
                        .opacity(node.isDirectory && !isSelected ? 0.7 : 1)
                    Text(node.isDirectory ? "●" : mark.kind.rawValue)
                        .scaledFont(.system(size: node.isDirectory ? 7 : 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(isSelected ? Color.white : GitColors.color(for: mark.kind))
                        .frame(width: 10)
                        .help(mark.kind.name)
                } else if !node.isDirectory {
                    Text(FileTreeView.formatSize(node.bytes))
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.75) : AppShellTokens.tertiaryInk)
                }
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { contextMenu }
        .draggable(node.url)
        .id(node.path)
    }

    private func tap() {
        model.focusKeys()
        let flags = NSEvent.modifierFlags
        // ⌘-click: the row joins (or leaves) the selection; nothing opens.
        if flags.contains(.command) {
            if model.extraSelection.contains(node.path) {
                model.extraSelection.remove(node.path)
            } else if model.selectedPath != node.path {
                model.extraSelection.insert(node.path)
            }
            return
        }
        // ⇧-click: every row from the selected one to this one.
        if flags.contains(.shift), let anchor = model.selectedPath, anchor != node.path {
            let paths = FileTreeOptions.visibleRows(model: model, marks: marks, options: options).map(\.node.path)
            if let from = paths.firstIndex(of: anchor), let to = paths.firstIndex(of: node.path) {
                model.extraSelection = Set(paths[min(from, to)...max(from, to)]).subtracting([anchor])
            } else {
                model.extraSelection.insert(node.path)
            }
            return
        }
        if node.isDirectory { model.toggleExpanded(node.path) }
        model.select(node, onOpenFile: options.onOpenFile)
    }

    private var indentGutter: some View {
        ForEach(0..<depth, id: \.self) { _ in
            Rectangle()
                .fill(Color.secondary.opacity(0.10))
                .frame(width: 1)
                .padding(.leading, 7)
                .padding(.trailing, 7)
        }
    }

    @ViewBuilder
    private func chevron(isOpen: Bool, isSelected: Bool) -> some View {
        if node.isDirectory {
            Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                .scaledFont(.system(size: 8, weight: .bold))
                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : AppShellTokens.tertiaryInk)
                .frame(width: 10)
        } else {
            Spacer().frame(width: 10)
        }
    }

    /// What a menu item acts on: the whole selection when this row is in
    /// it, else just this row (Finder's rule).
    private var targets: [String] {
        let selected = model.selectedPaths
        return selected.contains(node.path) ? selected : [node.path]
    }

    @ViewBuilder
    private var contextMenu: some View {
        let targets = targets
        Button("Reveal in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting(targets.map { URL(fileURLWithPath: $0) })
        }
        Button(targets.count == 1 ? "Copy Path" : "Copy \(targets.count) Paths") {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(targets.joined(separator: "\n"), forType: .string)
        }
        if node.isDirectory {
            // The tree never watches inside a git-ignored folder
            // (`CheckoutWatcher`): this brings one up to date.
            Button("Reload from Disk") { model.reloadFromDisk(node.path) }
        }
        if options.allowsDelete {
            NewItemMenuItems(model: model, folder: FileTreeModel.folder(for: node))
            Divider()
        }
        if targets.contains(where: { FileTreeModel.isDirectory($0) || FileKind.of(path: $0).isPlayable }) {
            Divider()
            Button("Play in Audio Player") { AudioPlaylistStore.shared.add(paths: targets, play: true) }
            Button("Add to Audio Player") { AudioPlaylistStore.shared.add(paths: targets, play: false) }
        }
        if options.allowsDelete {
            Divider()
            Button(targets.count == 1 ? "Delete" : "Delete \(targets.count) Items") {
                model.moveToTrash(targets)
            }
            .keyboardShortcut(.delete, modifiers: .command)
        }
        if !node.isDirectory {
            Divider()
            let files = model.selectedFiles
            if files.count == 2, files.contains(node.path) {
                Button("Compare Files") {
                    model.comparison = .files(files[0], files[1], root: model.rootPath)
                }
            }
            Button("Compare with Clipboard") { compareWithClipboard() }
                .disabled(NSPasteboard.general.string(forType: .string) == nil)
            Divider()
            Menu("Open With") {
                Button("Default App") {
                    NSWorkspace.shared.open(node.url)
                }
                Button("VS Code") { openWith(bundleID: "com.microsoft.VSCode") }
                Button("Xcode") { openWith(bundleID: "com.apple.dt.Xcode") }
                Button("TextEdit") { openWith(bundleID: "com.apple.TextEdit") }
            }
        }
    }

    /// The file (left) against the clipboard's text (right).
    private func compareWithClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string),
              let clip = try? FileCompare.writeClipboardText(text, like: node.path) else { return }
        model.comparison = FileComparison(
            leftPath: node.path, leftLabel: FileComparison.relative(node.path, root: model.rootPath),
            rightPath: clip, rightLabel: "Clipboard")
    }

    private func openWith(bundleID: String) {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            NSWorkspace.shared.open(node.url)
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([node.url], withApplicationAt: appURL, configuration: config) { _, _ in }
    }
}

/// A snapshot of a `GitChangesModel`'s marks, passed down the rows by
/// value so a change in it re-renders them.
///
/// Every row holds a copy, and SwiftUI compares each row's copy on every
/// update of the tree, so `==` must be O(1): it compares a fingerprint of
/// the contents taken once in `init`. A full dictionary compare per row
/// (rows × changed files, over bridged path strings) was ~75% of the main
/// thread in the stall samples of a big PR's tree (Oct 2026).
struct GitMarks: Equatable {
    let files: [String: GitChangesModel.Mark]
    let folders: [String: GitChangesModel.Mark]
    /// A count beside a file (a PR's findings in it).
    let badges: [String: Int]
    let badgeHelp: String
    private let fingerprint: Int

    static func == (lhs: GitMarks, rhs: GitMarks) -> Bool {
        lhs.fingerprint == rhs.fingerprint
    }

    func mark(for node: FileTreeNode) -> GitChangesModel.Mark? {
        node.isDirectory ? folders[node.path] : files[node.path]
    }

    /// Marks for changed files (absolute paths) and the rollup on every
    /// folder above them, up to `root`. A folder whose files changed in
    /// different ways reads as modified.
    init(changes: [(path: String, mark: GitChangesModel.Mark)], root: String, badges: [String: Int] = [:], badgeHelp: String = "") {
        var files: [String: GitChangesModel.Mark] = [:]
        var folders: [String: GitChangesModel.Mark] = [:]
        for (path, mark) in changes {
            var file = files[path] ?? GitChangesModel.Mark(kind: mark.kind)
            file.kind = mark.kind
            file.added += mark.added
            file.deleted += mark.deleted
            files[path] = file
            var dir = (path as NSString).deletingLastPathComponent
            while dir.count > root.count, dir.hasPrefix(root) {
                var folder = folders[dir] ?? GitChangesModel.Mark(kind: mark.kind)
                if folder.kind != mark.kind { folder.kind = .modified }
                folder.added += mark.added
                folder.deleted += mark.deleted
                folders[dir] = folder
                dir = (dir as NSString).deletingLastPathComponent
            }
        }
        self.init(files: files, folders: folders, badges: badges, badgeHelp: badgeHelp)
    }

    init(files: [String: GitChangesModel.Mark] = [:], folders: [String: GitChangesModel.Mark] = [:], badges: [String: Int] = [:], badgeHelp: String = "") {
        self.files = files
        self.folders = folders
        self.badges = badges
        self.badgeHelp = badgeHelp
        self.fingerprint = Self.fingerprint(files: files, folders: folders, badges: badges, badgeHelp: badgeHelp)
    }

    /// Order-independent hash of the contents (dictionary iteration order
    /// differs between equal dictionaries, so entries are summed).
    private static func fingerprint(files: [String: GitChangesModel.Mark], folders: [String: GitChangesModel.Mark], badges: [String: Int], badgeHelp: String) -> Int {
        func sum<V: Hashable>(_ dict: [String: V], salt: Int) -> Int {
            var total = salt &* dict.count
            for (key, value) in dict {
                var h = Hasher()
                h.combine(salt)
                h.combine(key)
                h.combine(value)
                total = total &+ h.finalize()
            }
            return total
        }
        var h = Hasher()
        h.combine(sum(files, salt: 1))
        h.combine(sum(folders, salt: 2))
        h.combine(sum(badges, salt: 3))
        h.combine(badgeHelp)
        return h.finalize()
    }
}

extension FileTreeView {
    static func formatSize(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1024.0
        return String(format: "%.1f MB", mb)
    }
}
