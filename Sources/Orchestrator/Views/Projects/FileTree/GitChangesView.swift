import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// Files mode's Changes list: the picked checkout's pending changes
/// grouped Conflicts / Staged / Changes / Untracked, each file with its
/// status letter, folder, `+added −deleted` and a five-block diffstat.
/// Clicking a file opens it in the content pane (same as the tree).
struct GitChangesView: View {
    @ObservedObject var changes: GitChangesModel
    @ObservedObject var tree: FileTreeModel
    /// Groups the user folded, in-memory per view.
    @State private var folded: Set<GitChange.Group> = []
    /// The discard waiting for confirmation. Hoisted here, never on a row.
    @State private var discardTarget: GitChange?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let error = changes.lastError {
                    Text(error)
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(GitColors.deleted)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
                if !changes.set.isRepo {
                    emptyState(symbol: "questionmark.folder", title: "Not a git repository", detail: nil)
                } else if changes.set.changes.isEmpty {
                    emptyState(symbol: "checkmark.circle", title: "Working tree clean", detail: aheadDetail)
                } else {
                    ForEach(GitChange.Group.allCases, id: \.self) { group in
                        let items = changes.set.changes(in: group)
                        if !items.isEmpty { section(group, items) }
                    }
                }
                Spacer(minLength: 40)
            }
            .padding(.vertical, 6)
        }
        .confirmationDialog(
            discardTitle,
            isPresented: Binding(get: { discardTarget != nil }, set: { if !$0 { discardTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button(discardTarget?.group == .untracked ? "Move to Trash" : "Discard Changes", role: .destructive) {
                if let target = discardTarget { changes.discard(target) }
                discardTarget = nil
            }
            Button("Cancel", role: .cancel) { discardTarget = nil }
        } message: {
            Text(discardTarget?.group == .untracked
                 ? "The file isn't tracked by git. It goes to the Trash."
                 : "Your edits since the last stage are lost.")
        }
    }

    private var discardTitle: String {
        guard let target = discardTarget else { return "" }
        return "Discard \((target.path as NSString).lastPathComponent)?"
    }

    private var aheadDetail: String? {
        guard let ahead = changes.set.ahead, ahead > 0 else { return nil }
        return "\(ahead) commit\(ahead == 1 ? "" : "s") not pushed"
    }

    private func emptyState(symbol: String, title: String, detail: String?) -> some View {
        VStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: symbol)
                .scaledFont(.system(size: 26, weight: .light))
                .foregroundStyle(symbol == "checkmark.circle" ? GitColors.added : Color.secondary)
            Text(title)
                .scaledFont(.system(size: 13, weight: .semibold))
            if let detail {
                Text(detail)
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    @ViewBuilder
    private func section(_ group: GitChange.Group, _ items: [GitChange]) -> some View {
        let open = !folded.contains(group)
        Button {
            if open { folded.insert(group) } else { folded.remove(group) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .scaledFont(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: 10)
                Text(group.title.uppercased())
                    .scaledFont(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                Text("\(items.count)")
                    .scaledFont(.system(size: 10, weight: .medium))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                Spacer()
                LineCounts(
                    added: items.reduce(0) { $0 + ($1.added ?? 0) },
                    deleted: items.reduce(0) { $0 + ($1.deleted ?? 0) })
            }
            .foregroundStyle(AppShellTokens.secondaryInk)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            switch group {
            case .staged: Button("Unstage All") { changes.unstageAll() }
            case .unstaged, .untracked: Button("Stage All") { changes.stageAll() }
            case .conflicts: EmptyView()
            }
        }
        if open {
            ForEach(items) { change in
                GitChangeRow(
                    change: change,
                    isSelected: tree.selectedPath == changes.absolutePath(of: change),
                    open: { openFile(change) },
                    menu: { menu(for: change) })
            }
        }
    }

    /// Opens the file on its diff: the Changes list is where you go to see
    /// what changed.
    private func openFile(_ change: GitChange) {
        guard change.kind != .deleted else { return }
        let path = changes.absolutePath(of: change)
        tree.diffPath = path
        tree.selectedPath = path
    }

    @ViewBuilder
    private func menu(for change: GitChange) -> some View {
        let url = URL(fileURLWithPath: changes.absolutePath(of: change))
        if change.kind != .deleted {
            Button("Open") { openFile(change) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
        }
        Divider()
        switch change.group {
        case .staged:
            Button("Unstage") { changes.unstage(change) }
        case .unstaged, .untracked, .conflicts:
            Button(change.group == .conflicts ? "Mark Resolved (Stage)" : "Stage") { changes.stage(change) }
        }
        if change.group == .unstaged || change.group == .untracked {
            Button(change.group == .untracked ? "Move to Trash…" : "Discard Changes…", role: .destructive) {
                discardTarget = change
            }
        }
    }
}

/// One file in the Changes list.
private struct GitChangeRow<Menu: View>: View {
    let change: GitChange
    let isSelected: Bool
    let open: () -> Void
    @ViewBuilder let menu: () -> Menu

    var body: some View {
        let name = (change.path as NSString).lastPathComponent
        let dir = (change.path as NSString).deletingLastPathComponent
        let from = change.origPath.map { "from " + ($0 as NSString).lastPathComponent }
        let detail = [from, dir.isEmpty ? nil : dir].compactMap { $0 }.joined(separator: " · ")

        Button(action: open) {
            HStack(spacing: 7) {
                Text(change.kind.rawValue)
                    .scaledFont(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(isSelected ? Color.white : GitColors.color(for: change.kind))
                    .frame(width: 12)
                    .help(change.kind.name)
                Text("\(Text(name).foregroundColor(isSelected ? .white : (change.kind == .deleted ? .secondary : .primary)).strikethrough(change.kind == .deleted))\(Text(detail.isEmpty ? "" : "  " + detail).foregroundColor(isSelected ? Color.white.opacity(0.75) : Color.secondary.opacity(0.8)))")
                    .scaledFont(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if change.isBinary {
                    Text("binary")
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.75) : Color.secondary)
                } else {
                    LineCounts(added: change.added ?? 0, deleted: change.deleted ?? 0, onAccent: isSelected)
                    DiffStatBar(added: change.added ?? 0, deleted: change.deleted ?? 0)
                }
            }
            .padding(.vertical, 4)
            .padding(.leading, 22)
            .padding(.trailing, 8)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(change.origPath.map { "\($0) → \(change.path)" } ?? change.path)
        .contextMenu { menu() }
    }
}

/// `+12 −3`, each side shown only when non-zero.
struct LineCounts: View {
    let added: Int
    let deleted: Int
    var onAccent = false

    var body: some View {
        HStack(spacing: 4) {
            if added > 0 {
                Text("+\(added)").foregroundStyle(onAccent ? Color.white : GitColors.added)
            }
            if deleted > 0 {
                Text("−\(deleted)").foregroundStyle(onAccent ? Color.white.opacity(0.85) : GitColors.deleted)
            }
        }
        .scaledFont(.system(size: 10, weight: .medium, design: .monospaced))
        .lineLimit(1)
        .fixedSize()
    }
}

/// GitHub's five blocks: green for the added share, red for the deleted.
private struct DiffStatBar: View {
    let added: Int
    let deleted: Int

    var body: some View {
        let total = added + deleted
        var green = total == 0 ? 0 : Int((Double(added) / Double(total) * 5).rounded())
        if added > 0 && green == 0 { green = 1 }
        if deleted > 0 && green == 5 { green = 4 }
        let red = total == 0 ? 0 : 5 - green
        return HStack(spacing: 1) {
            ForEach(0..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < green ? GitColors.added : (i < green + red ? GitColors.deleted : Color.secondary.opacity(0.25)))
                    .frame(width: 5, height: 5)
            }
        }
        .accessibilityHidden(true)
    }
}

enum GitColors {
    static let added = DiffPalette.added
    static let deleted = DiffPalette.deleted
    static let modified = DiffPalette.modified
    static let renamed = DiffPalette.renamed

    static func color(for kind: GitChange.Kind) -> Color {
        switch kind {
        case .added, .untracked: return added
        case .deleted, .conflicted: return deleted
        case .renamed, .copied: return renamed
        case .modified, .typeChanged: return modified
        }
    }
}
