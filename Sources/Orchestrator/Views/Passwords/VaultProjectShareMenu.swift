import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// "Shared with projects" on an entry: tick the projects whose environment
/// sets may take values from it (`VaultShares`). Unticking one empties the
/// copies that project's linked variables hold (`VaultEnvLinkSync`).
struct VaultProjectShareMenu: View {
    let entryID: String
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var shares: VaultShares

    var body: some View {
        let shared = shares.projects(sharing: entryID)
        Menu {
            Section("Shared with projects") {
                ForEach(VaultShareProjects.ordered(store.roots)) { root in
                    Toggle(root.displayTitle, isOn: Binding(
                        get: { shared.contains(root.id) },
                        set: { shares.setShared($0, entryID: entryID, projectID: root.id) }
                    ))
                }
            }
        } label: {
            Label(shared.isEmpty ? "Share" : "Shared (\(shared.count))", systemImage: "folder.badge.person.crop")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Pick the projects whose environments can take values from this entry")
    }
}

/// Chips naming the projects an entry is shared with.
struct VaultSharedProjectChips: View {
    let entryID: String
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var shares: VaultShares

    var body: some View {
        let ids = shares.projects(sharing: entryID)
        let roots = VaultShareProjects.ordered(store.roots.filter { ids.contains($0.id) })
        if !roots.isEmpty {
            HStack(spacing: AppShellTokens.paddingXS) {
                ForEach(roots) { root in
                    Chip(label: root.displayTitle, color: .accentColor, icon: "folder")
                }
            }
        }
    }
}

@MainActor
enum VaultShareProjects {
    static func ordered(_ roots: [RootProject]) -> [RootProject] {
        roots.sorted { $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending }
    }
}
