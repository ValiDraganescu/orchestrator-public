import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPullRequests

/// Board 2's file column, left of the diff: the Projects tab's own file
/// tree (`FileTreeView`) over the review's worktree, marked with the PR's
/// changes (status letter, `+/−`, folder rollups) and the findings in each
/// file. **Changed** shows only the changed files and their folders, all
/// expanded; **All files** is the whole tree at the PR head, where opening
/// an unchanged file shows it whole. Files the PR deletes aren't on disk,
/// so they're listed under the tree.
struct ChangedFilesColumn: View {
    @ObservedObject var model: ReviewWorkspaceModel
    let review: ReviewRecord
    let findings: [Finding]
    let selectedPath: String?
    let isVisible: Bool
    let selectPath: (String) -> Void
    let openAnyFile: () -> Void

    @AppStorage("pullRequests.filesShowAll") private var showAll = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let root = review.worktreePath {
                let tree = model.fileTree(root: root)
                VStack(spacing: 0) {
                    FileTreeView(model: tree, marks: marks(root: root), onlyMarked: !showAll, allowsDelete: false) { path in
                        selectPath(relative(path, root: root))
                    }
                    .frame(maxHeight: .infinity)
                    removedFiles
                }
                // Changed files sit in folders the tree loads lazily: open them.
                .task(id: TreeKey(files: model.files.map(\.path), showAll: showAll)) {
                    tree.expandToShow(model.files.map { (root as NSString).appendingPathComponent($0.path) })
                }
                .onChange(of: selectedPath, initial: true) { _, path in
                    tree.selectedPath = path.map { (root as NSString).appendingPathComponent($0) }
                }
            } else {
                EmptyState(icon: "folder.badge.questionmark", iconSize: 28, title: "No worktree", message: "The review's checkout isn't there.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    private struct TreeKey: Hashable {
        var files: [String]
        var showAll: Bool
    }

    private var header: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Picker("", selection: $showAll) {
                Text("Changed \(model.files.count)").tag(false)
                Text("All files").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            Spacer(minLength: 0)
            if model.loadingFiles {
                ProgressView().controlSize(.small)
            }
            IconButton(symbol: "magnifyingglass", help: "Open any file at the PR head, by path (⌘P)", size: 11, action: openAnyFile)
                .keyboardShortcut(isVisible ? KeyboardShortcut("p", modifiers: .command) : nil)
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .frame(height: 34)
    }

    /// The PR's files as the tree's marks, with the findings in each.
    private func marks(root: String) -> GitMarks {
        var badges: [String: Int] = [:]
        for finding in findings {
            guard let path = finding.path else { continue }
            badges[(root as NSString).appendingPathComponent(path), default: 0] += 1
        }
        return GitMarks(changes: model.files.map { file in
            ((root as NSString).appendingPathComponent(file.path),
             GitChangesModel.Mark(kind: Self.kind(file.status), added: file.additions, deleted: file.deletions))
        }, root: root, badges: badges, badgeHelp: "Findings in this file")
    }

    static func kind(_ status: String) -> GitChange.Kind {
        switch status {
        case "added": return .added
        case "removed": return .deleted
        case "renamed": return .renamed
        case "copied": return .copied
        default: return .modified
        }
    }

    private func relative(_ path: String, root: String) -> String {
        path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
    }

    @ViewBuilder
    private var removedFiles: some View {
        let removed = model.files.filter { $0.status == "removed" }
        if !removed.isEmpty {
            Divider()
            ScrollView {
            VStack(alignment: .leading, spacing: 0) {
            Text("Removed in this PR")
                .scaledFont(.system(size: 10, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .padding(.horizontal, AppShellTokens.paddingL)
                .padding(.top, AppShellTokens.paddingM)
                .padding(.bottom, 2)
            ForEach(removed) { file in
                let on = file.path == selectedPath
                Button { selectPath(file.path) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc")
                            .scaledFont(.system(size: 11))
                            .frame(width: 14)
                        Text(file.path)
                            .scaledFont(.system(size: 12, design: .monospaced))
                            .strikethrough()
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        LineCounts(added: file.additions, deleted: file.deletions, onAccent: on)
                    }
                    .foregroundStyle(on ? Color.white : GitColors.deleted)
                    .padding(.vertical, 3)
                    .padding(.horizontal, 6)
                    .background(
                        RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                            .fill(on ? Color.accentColor : Color.clear)
                    )
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(file.path)
            }
            }
            .padding(.bottom, AppShellTokens.paddingM)
            }
            .frame(maxHeight: 160)
        }
    }
}
