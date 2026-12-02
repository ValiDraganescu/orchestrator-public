import SwiftUI
import OrchestratorCore
import OrchestratorShared
import OrchestratorUI
import OrchestratorPullRequests
import OrchestratorSyntax

/// Board 2's middle pane: the file column (`ChangedFilesColumn`, the
/// project file tree marked with the PR's changes), the path header, and
/// the selected file's diff. Loads through the review's
/// `ReviewWorkspaceModel` when the selection changes; a throw from the
/// store shows inline.
struct DiffPane: View {
    @EnvironmentObject private var store: PullRequestStore
    @ObservedObject var model: ReviewWorkspaceModel
    let review: ReviewRecord
    let findings: [Finding]
    let selectedPath: String?
    let selectedFindingID: String?
    let isVisible: Bool
    @Binding var selection: DiffSelection?
    let selectPath: (String) -> Void
    let openAnyFile: () -> Void
    let onSelectFinding: (Finding) -> Void
    let onAsk: (String, DiffSelection, DiffLayout) -> Void
    let onNewFinding: (String, DiffSelection, DiffLayout) -> Void
    let onEditInCompose: (Finding) -> Void
    /// The file column's width, as `ReviewWorkspace` fits it to the window
    /// (kept in `pullRequests.filesWidth`).
    @Binding var filesWidth: CGFloat
    @AppStorage(DiffStyle.wholeFileKey) private var wholeFile = false
    /// ⌘F in the diff; the query outlives the file.
    @StateObject private var find = FindSession()

    var body: some View {
        HStack(spacing: 0) {
            ChangedFilesColumn(
                model: model, review: review, findings: findings, selectedPath: selectedPath,
                isVisible: isVisible, selectPath: selectPath, openAnyFile: openAnyFile)
            .frame(width: filesWidth)
            PaneSplitter(width: $filesWidth, range: ReviewWorkspace.filesRange, edge: .leading)
            diffColumn
        }
        .background(AppShellTokens.contentBackground, in: Rectangle())
        .background {
            FindKeyCatcher(session: find, defaultPane: { [isVisible, selectedPath] in isVisible && selectedPath != nil ? .diff : nil })
                .frame(width: 0, height: 0)
        }
        .onChange(of: selectedPath) { _, _ in find.reset() }
        .task(id: review.id) {
            await model.loadFiles(store: store, review: review)
            await model.preloadDiffs(store: store, review: review)
        }
        .task(id: TaskKey(path: selectedPath, filesLoaded: model.filesLoaded, wholeFile: wholeFile)) {
            guard let path = selectedPath, model.filesLoaded else { return }
            // A changed file shows its diff; any other (opened from All
            // files) shows whole, as "Open any file…" does.
            if model.files.contains(where: { $0.path == path }) {
                await model.loadDiff(store: store, review: review, path: path)
                if wholeFile { await model.loadWholeDiff(store: store, review: review, path: path) }
            } else if model.diffs[path] == nil {
                await model.loadWholeFile(store: store, review: review, path: path)
            }
        }
    }

    private struct TaskKey: Hashable {
        var path: String?
        var filesLoaded: Bool
        var wholeFile: Bool
    }

    /// The diff shown: with "Whole file", the changed file's whole-file
    /// diff once loaded (the changes meanwhile).
    private func shownLayout(_ path: String) -> DiffLayout? {
        if wholeFile, let whole = model.wholeLayouts[path] { return whole }
        return model.layouts[path]
    }

    private var diffColumn: some View {
        VStack(spacing: 0) {
            if let path = selectedPath {
                pathHeader(path)
                Divider()
                content(path)
            } else if let error = model.filesError {
                EmptyState(icon: "exclamationmark.triangle", iconSize: 36, iconColor: GitColors.modified, title: "Couldn't list the changed files", message: error) {
                    Button("Try again") { Task { await model.loadFiles(store: store, review: review, force: true) } }.controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.filesLoaded && model.files.isEmpty {
                // Seen once a merged PR's base caught up with its head: the
                // store's merge-base is the head itself and nothing differs.
                EmptyState(icon: "doc.text.magnifyingglass", iconSize: 36, title: "No changes between base and head",
                           message: "The worktree's \(review.baseRef) already contains \(PullRequestFormatting.shortSHA(review.headSHA)). Open any file with ⌘P to read it.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyState(icon: "doc.text.magnifyingglass", iconSize: 36, title: "Pick a file", message: "The changed files are in the column on the left.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func pathHeader(_ path: String) -> some View {
        HStack(spacing: AppShellTokens.paddingM) {
            MonoText(path, size: 11, color: .secondary)
                .truncationMode(.middle)
                .textSelection(.enabled)
            if model.files.contains(where: { $0.path == path }) {
                Chip(label: "diff against \(review.baseRef)", color: .secondary, size: .compact)
            } else {
                Chip(label: "whole file", color: .secondary, size: .compact)
            }
            let count = findings.filter { $0.path == path }.count
            if count > 0 {
                Chip(label: "\(count) finding\(count == 1 ? "" : "s") here", color: GitColors.modified, size: .compact)
            }
            Spacer()
            if model.loadingPaths.contains(path) {
                ProgressView().controlSize(.small)
            }
            DiffViewControls()
            IconButton(symbol: "arrow.clockwise", help: "Reload this diff", size: 10) {
                Task {
                    await model.loadDiff(store: store, review: review, path: path, force: true)
                    if wholeFile { await model.loadWholeDiff(store: store, review: review, path: path, force: true) }
                }
            }
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, 5)
    }

    /// A mark on every finding's anchor line, the selected one bright.
    static func marks(for findings: [Finding], selectedID: String?) -> [Int: DiffMark] {
        var marks: [Int: DiffMark] = [:]
        for finding in findings {
            guard let line = finding.line else { continue }
            let selected = finding.id == selectedID || marks[line]?.isSelected == true
            if marks[line] == nil {
                marks[line] = DiffMark(color: GitColors.modified, help: "\(finding.severity.label): \(finding.title)", isSelected: selected)
            } else {
                marks[line]?.isSelected = selected
            }
        }
        return marks
    }

    @ViewBuilder
    private func content(_ path: String) -> some View {
        if let layout = shownLayout(path) {
            let here = findings.filter { $0.path == path }
            let selected = here.first { $0.id == selectedFindingID }
            DiffView(
                layout: layout,
                marks: Self.marks(for: here, selectedID: selectedFindingID),
                selection: $selection,
                scrollTarget: selected.flatMap { f in f.line.flatMap { layout.rowByNewLine[$0] }.map { (AnyHashable(f.id), $0, UnitPoint.center) } },
                find: find,
                onTapMark: { line in
                    if let finding = here.first(where: { $0.line == line }) { onSelectFinding(finding) }
                },
                below: { line in
                    if let selected, selected.line == line {
                        DraftCommentCard(finding: selected) { onEditInCompose(selected) }
                            .padding(.leading, 116)
                            .padding(.trailing, AppShellTokens.paddingXL)
                            .padding(.vertical, AppShellTokens.paddingM)
                    }
                },
                selectionActions: { selection in
                    Button("Ask the reviewer…") { onAsk(path, selection, layout) }
                        .buttonStyle(.borderedProminent)
                    Button("New finding here") { onNewFinding(path, selection, layout) }
                })
            // Per file: the row frames and drag state are this file's.
            .id(path)
            .findBar(find, pane: .diff)
        } else if let error = model.diffErrors[path] {
            EmptyState(icon: "exclamationmark.triangle", iconSize: 32, iconColor: GitColors.modified, title: "Couldn't load the diff", message: error)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(0..<12, id: \.self) { i in
                    SkeletonLine(width: i % 3 == 0 ? .long : (i % 3 == 1 ? .medium : .full))
                }
            }
            .padding(AppShellTokens.paddingXL)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// "Open any file…": a path at the PR head, with the changed files as
/// suggestions. Hoisted on the screen (`PullRequestsUIState.openFilePrompt`).
struct OpenFileSheet: View {
    let changedPaths: [String]
    let open: (String) -> Void
    let onDone: () -> Void

    @State private var query = ""
    @FocusState private var focused: Bool

    private var suggestions: [String] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return changedPaths }
        return changedPaths.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            TextField("Path at the PR head", text: $query, prompt: Text("src/…"))
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(submit)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(suggestions, id: \.self) { path in
                        Button {
                            open(path)
                            onDone()
                        } label: {
                            MonoText(path, size: 11, color: .primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, AppShellTokens.paddingM)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if suggestions.isEmpty {
                        Text("Press Return to open \u{201C}\(query)\u{201D} as typed.")
                            .scaledFont(.system(size: 11))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .padding(AppShellTokens.paddingM)
                    }
                }
            }
            .frame(height: 220)
            HStack {
                Spacer()
                Button("Cancel", action: onDone).keyboardShortcut(.cancelAction)
                Button("Open", action: submit).keyboardShortcut(.defaultAction)
                    .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(AppShellTokens.paddingXL)
        .frame(width: 520)
        .onAppear { focused = true }
    }

    private func submit() {
        let path = query.trimmingCharacters(in: .whitespaces)
        if !path.isEmpty {
            open(path)
            onDone()
        } else if let first = suggestions.first {
            open(first)
            onDone()
        }
    }
}

#Preview("Diff pane") {
    @Previewable @State var selection: DiffSelection?
    DiffPane(
        model: PullRequestsMockData.workspaceModel(), review: PullRequestsMockData.review,
        findings: PullRequestsMockData.findings, selectedPath: PullRequestsMockData.diff.path, selectedFindingID: "f1",
        isVisible: true, selection: $selection,
        selectPath: { _ in }, openAnyFile: {}, onSelectFinding: { _ in },
        onAsk: { _, _, _ in }, onNewFinding: { _, _, _ in }, onEditInCompose: { _ in }, filesWidth: .constant(260))
    .environmentObject(PullRequestsMockData.emptyStore())
    .frame(width: 800, height: 600)
}
