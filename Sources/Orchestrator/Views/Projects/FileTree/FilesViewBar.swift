import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// The Tree | Changes switch at the top of Files mode, with the pending
/// file count, the checkout's `+added −deleted`, ahead/behind upstream,
/// the tree's show / hide menu (`FileTreeFilterMenu`) and the git menu
/// (`GitActionsMenu`: refresh, pull with local changes stashed). It shows in both views, so it owns the git watcher:
/// changes refresh while Files mode is up, whichever list is showing.
struct FilesViewBar: View {
    @Binding var view: FilesView
    @ObservedObject var changes: GitChangesModel

    var body: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            // The system segmented control; text labels with room, icons
            // in a narrow sidebar (a label wrapped there: "Chang/es").
            ViewThatFits(in: .horizontal) {
                switcher(labels: true)
                switcher(labels: false)
            }
            if changes.set.fileCount > 0 {
                Text("\(changes.set.fileCount)")
                    .scaledFont(.system(size: 9, weight: .bold))
                    // The ground's color: white on the deep light-mode
                    // orange, dark on the bright dark-mode one.
                    .foregroundStyle(Color(nsColor: .textBackgroundColor))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(GitColors.modified))
                    .fixedSize()
                    .help("\(changes.set.fileCount) changed files")
            }
            Spacer(minLength: 4)
            if changes.set.isRepo {
                if let ahead = changes.set.ahead, let behind = changes.set.behind, ahead + behind > 0 {
                    Text("↑\(ahead) ↓\(behind)")
                        .scaledFont(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .help("\(ahead) ahead, \(behind) behind upstream")
                }
                LineCounts(added: changes.set.added, deleted: changes.set.deleted)
            }
            if view == .tree { FileTreeFilterMenu() }
            GitActionsMenu(changes: changes)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .safeAreaInset(edge: .bottom, spacing: 0) { GitPullOutcomeLine(changes: changes) }
        // Keyed on the model: picking another checkout hands this view a
        // different one, which must start watching (and the old one stop).
        .task(id: ObjectIdentifier(changes)) {
            let model = changes
            model.startWatching()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
            }
            model.stopWatching()
        }
    }

    private func switcher(labels: Bool) -> some View {
        Picker("Files", selection: $view) {
            item(.tree, icon: "list.bullet.indent", label: "Tree", labels: labels)
            item(.changes, icon: "plus.forwardslash.minus", label: "Changes", labels: labels)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
    }

    @ViewBuilder
    private func item(_ value: FilesView, icon: String, label: String, labels: Bool) -> some View {
        Group {
            if labels {
                Text(label)
            } else {
                Image(systemName: icon).accessibilityLabel(label)
            }
        }
        .help(label)
        .tag(value)
    }
}
