import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorSecurity

/// The Security tab's sidebar column: Feed views with their counts, This Mac
/// + Projects with their worst-finding badge (the store's summaries), the
/// Watchlist terms. Picks `SecurityTabUIState.scope`. Counts and the
/// watchlist are loaded off main, keyed on the store's `changeCount`.
struct SecuritySidebar: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var terminals: TerminalStore
    @EnvironmentObject private var store: SecurityStore

    var body: some View {
        SecuritySidebarBody(ui: state.security, store: store, terminals: terminals,
                            actions: SecurityActions.make(store: store, terminals: terminals, state: state))
    }
}

private struct SecuritySidebarBody: View {
    @ObservedObject var ui: SecurityTabUIState
    @ObservedObject var store: SecurityStore
    @ObservedObject var terminals: TerminalStore
    let actions: SecurityActions
    @State private var newTerm = ""
    @State private var addingTerm = false

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: AppShellTokens.titleBarInsetHeight)
            ScrollView {
                VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                    SidebarSection(title: "Feed", icon: "dot.radiowaves.left.and.right", isExpanded: $ui.feedExpanded, trailing: {}) {
                        ForEach(SecurityFeedView.allCases) { view in
                            feedRow(view)
                        }
                    }
                    SidebarSection(title: "Projects", icon: "folder", isExpanded: $ui.projectsExpanded,
                                   count: terminals.orderedRoots.count + 1, trailing: {}) {
                        thisMacRow
                        ForEach(terminals.orderedRoots) { root in
                            projectRow(root)
                        }
                    }
                    SidebarSection(title: "Watchlist", icon: "eye", style: .library, isExpanded: $ui.watchlistExpanded,
                                   count: ui.watchlist.count, trailing: {}) {
                        watchlist
                    }
                }
                .padding(.horizontal, AppShellTokens.paddingM)
                .padding(.vertical, AppShellTokens.paddingM)
            }
        }
        .task(id: store.changeCount) { await load() }
    }

    /// The feed counts (one bounded query per view) and the watchlist.
    private func load() async {
        var counts: [SecurityFeedView: Int] = [:]
        for view in SecurityFeedView.allCases {
            counts[view] = await store.feed(view: view, limit: 1000).count
        }
        let terms = await store.watchlist()
        ui.feedCounts = counts
        ui.watchlist = terms
    }

    private func feedRow(_ view: SecurityFeedView) -> some View {
        let scope = SecurityScope.feed(view)
        let count = ui.feedCounts[view] ?? 0
        return SidebarRow(
            id: view.id, isSelected: ui.scope == scope, label: view.title, icon: .symbol(view.icon),
            tint: .secondary, onTap: { ui.scope = scope },
            trailing: {
                if count > 0 {
                    if view == .kev {
                        Chip(label: "\(count)", color: SecurityColors.kev, size: .compact)
                    } else {
                        SidebarRowCount(count: count, isSelected: ui.scope == scope)
                    }
                }
            },
            contextMenu: {})
    }

    private var thisMacRow: some View {
        SidebarRow(
            id: "thisMac", isSelected: ui.scope == .thisMac, label: "This Mac",
            icon: .symbol("desktopcomputer"), tint: .secondary, onTap: { ui.scope = .thisMac },
            trailing: { SecurityBadgePill(summary: store.thisMacSummary) },
            contextMenu: {
                Button("Rescan This Mac") { actions.rescan(nil) }.disabled(store.isScanning(projectID: nil))
            })
    }

    private func projectRow(_ root: RootProject) -> some View {
        let scope = SecurityScope.project(root.id)
        let summary = store.projectSummaries[root.id] ?? .empty
        return SidebarRow(
            id: root.id, isSelected: ui.scope == scope, label: root.displayTitle, icon: .symbol("folder"),
            tint: .secondary, onTap: { ui.scope = scope },
            trailing: {
                if summary.isEmpty {
                    Text("clean").scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.tertiaryInk)
                } else {
                    SecurityBadgePill(summary: summary)
                }
            },
            contextMenu: {
                Button("Rescan") { actions.rescan(root.id) }.disabled(store.isScanning(projectID: root.id))
            })
    }

    @ViewBuilder
    private var watchlist: some View {
        FlowChips(terms: ui.watchlist) { term in
            Chip(label: term, color: .secondary, style: .outlined)
                .contextMenu {
                    Button("Remove “\(term)”") { actions.removeWatchlistTerm(term) }
                }
        }
        if addingTerm {
            HStack(spacing: AppShellTokens.paddingS) {
                TextField("Vendor, product or word", text: $newTerm)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit(commitTerm)
                Button("Add", action: commitTerm)
                    .controlSize(.small)
                    .disabled(newTerm.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel") { addingTerm = false; newTerm = "" }
                    .controlSize(.small)
            }
            .padding(.horizontal, AppShellTokens.paddingS)
        } else {
            Button {
                addingTerm = true
            } label: {
                Label("Add", systemImage: "plus")
                    .scaledFont(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppShellTokens.secondaryInk)
            .padding(.horizontal, AppShellTokens.paddingS)
        }
    }

    private func commitTerm() {
        let term = newTerm.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        actions.addWatchlistTerm(term)
        newTerm = ""
        addingTerm = false
    }
}

/// Chips wrapped over lines (the sidebar is narrow).
struct FlowChips<Content: View>: View {
    let terms: [String]
    @ViewBuilder let chip: (String) -> Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 70), alignment: .leading)], alignment: .leading, spacing: 4) {
            ForEach(terms, id: \.self) { term in chip(term) }
        }
        .padding(.horizontal, AppShellTokens.paddingS)
    }
}
