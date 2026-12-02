import SwiftUI
import OrchestratorUI

/// What the file tree leaves out: dot files and folders, and what git
/// ignores. Two app-wide switches (every tree, every project), both on by
/// default; the selected row always shows (`FileTreeOptions.shows`).
enum FileTreeFilter {
    static let showHiddenKey = "fileTree.showHidden"
    static let showIgnoredKey = "fileTree.showIgnored"
}

/// The two switches as menu items: the files bar's menu and the tree's
/// right-click on empty space.
struct FileTreeFilterToggles: View {
    @AppStorage(FileTreeFilter.showHiddenKey) private var showHidden = true
    @AppStorage(FileTreeFilter.showIgnoredKey) private var showIgnored = true

    var body: some View {
        Toggle("Show Hidden Files", isOn: $showHidden)
        Toggle("Show Git-Ignored Files", isOn: $showIgnored)
    }
}

/// The files bar's filter button: a menu holding the two switches, tinted
/// while something is left out.
struct FileTreeFilterMenu: View {
    @AppStorage(FileTreeFilter.showHiddenKey) private var showHidden = true
    @AppStorage(FileTreeFilter.showIgnoredKey) private var showIgnored = true

    var body: some View {
        Menu {
            FileTreeFilterToggles()
        } label: {
            Image(systemName: showHidden && showIgnored ? "eye" : "eye.slash")
                .scaledFont(.system(size: 11))
                .foregroundStyle(showHidden && showIgnored ? AppShellTokens.secondaryInk : Color.accentColor)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Show or hide hidden and git-ignored files")
    }
}
