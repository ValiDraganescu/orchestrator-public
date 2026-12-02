import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorShared
import OrchestratorSyntax
import OrchestratorUI

/// Two files to compare: the tree's "Compare Files" (two ⌘-selected
/// files) or "Compare with Clipboard" (a file and the clipboard's text,
/// saved to a temporary file). Set on `FileTreeModel.comparison`; the
/// tree presents `CompareFilesSheet` for it.
struct FileComparison: Identifiable, Equatable {
    let id = UUID()
    var leftPath: String
    var leftLabel: String
    var rightPath: String
    var rightLabel: String

    static func files(_ a: String, _ b: String, root: String) -> FileComparison {
        FileComparison(leftPath: a, leftLabel: relative(a, root: root), rightPath: b, rightLabel: relative(b, root: root))
    }

    static func relative(_ path: String, root: String) -> String {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    var swapped: FileComparison {
        FileComparison(leftPath: rightPath, leftLabel: rightLabel, rightPath: leftPath, rightLabel: leftLabel)
    }
}

/// The comparison in the app's one diff view (`DiffView`, so Unified |
/// Split and Whole file apply), left = base, right = head. Swap flips
/// them; ⌘F finds in the lines.
struct CompareFilesSheet: View {
    let comparison: FileComparison
    let onDone: () -> Void

    @AppStorage(DiffStyle.wholeFileKey) private var wholeFile = false
    @State private var sides: FileComparison
    @State private var result: FileCompare.Result?
    @State private var layout: DiffLayout?
    @State private var selection: DiffSelection?
    @StateObject private var find = FindSession()

    init(comparison: FileComparison, onDone: @escaping () -> Void) {
        self.comparison = comparison
        self.onDone = onDone
        _sides = State(initialValue: comparison)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .frame(minWidth: 900, idealWidth: 1200, minHeight: 560, idealHeight: 800)
        .background(AppShellTokens.contentBackground, in: Rectangle())
        .background {
            FindKeyCatcher(session: find, defaultPane: { [layout] in layout == nil ? nil : .diff })
                .frame(width: 0, height: 0)
        }
        .task(id: TaskKey(left: sides.leftPath, right: sides.rightPath, wholeFile: wholeFile)) { await load() }
    }

    private struct TaskKey: Hashable {
        var left: String
        var right: String
        var wholeFile: Bool
    }

    private var header: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            side(sides.leftLabel, color: DiffPalette.deleted)
            Image(systemName: "arrow.right")
                .scaledFont(.system(size: 10, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
            side(sides.rightLabel, color: DiffPalette.added)
            if case .diff(let diff) = result {
                Text("+\(diff.added)").foregroundStyle(DiffPalette.added)
                    .scaledFont(.system(size: 11, weight: .medium).monospacedDigit())
                Text("−\(diff.removed)").foregroundStyle(DiffPalette.deleted)
                    .scaledFont(.system(size: 11, weight: .medium).monospacedDigit())
            }
            Spacer()
            DiffViewControls()
            IconButton(symbol: "arrow.left.arrow.right", help: "Swap the sides", size: 11) { sides = sides.swapped }
            Button("Done", action: onDone)
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingM)
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    private func side(_ label: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
                .scaledFont(.system(size: 12, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch result {
        case nil:
            ProgressView().controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .identical:
            EmptyState(icon: "equal.circle", iconSize: 34, title: "The files are identical")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            EmptyState(icon: "exclamationmark.triangle", iconSize: 34, iconColor: GitColors.modified, title: "Couldn't compare the files", message: message)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .diff:
            if let layout {
                DiffView(
                    layout: layout,
                    fontSize: 12.5,
                    selection: $selection,
                    scrollTarget: layout.firstChangeRow.map { (AnyHashable(layout.id), max(0, $0 - 3), UnitPoint.top) },
                    find: find,
                    selectionActions: { _ in EmptyView() })
                .id(layout.id)
                .findBar(find, pane: .diff)
            }
        }
    }

    private func load() async {
        let left = sides.leftPath, right = sides.rightPath
        let context = wholeFile ? FileDiff.wholeFileContext : 3
        let computed = await Task.detached(priority: .userInitiated) { () -> (FileCompare.Result, DiffLayout?) in
            let result = FileCompare.compare(left: left, right: right, languagePath: right, context: context)
            guard case .diff(let diff) = result else { return (result, nil) }
            let layout = DiffLayout(diff: diff)
            DiffHighlights.shared.prewarm(layout)
            return (result, layout)
        }.value
        guard !Task.isCancelled else { return }
        selection = nil
        layout = computed.1
        result = computed.0
    }
}
