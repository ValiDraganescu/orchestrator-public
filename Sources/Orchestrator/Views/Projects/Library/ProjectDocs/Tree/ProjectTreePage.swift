import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The Project tree tool window: every page of the project by entry point, read from the code by the
/// profile's `tree` module. Each page lists the features whose docs mention its path and opens
/// its source file. Everything the operator picks is in `ProjectDocsNavigation`.
struct ProjectTreePage: View {
    let project: RootProject
    let docs: URL
    @EnvironmentObject private var store: ProjectDocsStore
    @EnvironmentObject private var trees: ProjectTreeStore

    var body: some View {
        ProjectTreePageBody(project: DocsProject(project), docs: docs, navigation: store.navigation(for: project.id),
                            revision: store.revision(of: project.id), folder: store.folder(of: project.id),
                            content: trees.contents[project.id], isLoading: trees.loading.contains(project.id))
    }
}

private struct ProjectTreePageBody: View {
    let project: DocsProject
    let docs: URL
    @ObservedObject var navigation: ProjectDocsNavigation
    let revision: Int
    /// The docs folder, relative to the main checkout.
    let folder: String
    let content: ProjectTreeStore.Content?
    let isLoading: Bool
    @EnvironmentObject private var trees: ProjectTreeStore
    @Environment(\.openDocsLink) private var openDocsLink
    @Environment(\.openDocsFile) private var openDocsFile

    var body: some View {
        Group {
            switch content {
            case nil:
                VStack(spacing: AppShellTokens.paddingL) {
                    ProgressView().controlSize(.small)
                    Text("Reading the routes…")
                        .scaledFont(.system(size: 12))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .noModule:
                ProjectTreeNoModule(profile: docs.appendingPathComponent(DocsProfile.fileName), isLoading: isLoading,
                                    reload: reload)
            case .failed(let error):
                ProjectTreeFailure(error: error, module: module(of: error), isLoading: isLoading, reload: reload)
            case .tree(let tree):
                loaded(tree)
            }
        }
        // The docs changed (a feature now mentions a page, the profile names another module):
        // read again. The store skips the read when nothing it depends on moved.
        .task(id: revision) { await trees.load(project, docs: docs, revision: revision) }
    }

    private func reload() {
        Task { await trees.load(project, docs: docs, revision: revision, force: true) }
    }

    /// The module file, for the errors that are about its code.
    private func module(of error: ProjectTreeError) -> URL? {
        switch error {
        case .moduleFailed, .badOutput, .timedOut:
            return trees.modules[project.id].map { project.mainCheckout.appendingPathComponent($0) }
        case .nodeMissing, .moduleMissing, .launchFailed:
            return nil
        }
    }

    @ViewBuilder
    private func loaded(_ tree: ProjectTree) -> some View {
        let listing = ProjectTreeListing.make(tree, query: navigation.treeQuery, toggled: navigation.toggledTreeGroups)
        VStack(spacing: 0) {
            ProjectTreeHeader(navigation: navigation, tree: tree, listing: listing, isLoading: isLoading, reload: reload)
            Divider().opacity(0.6)
            if tree.entries.isEmpty {
                DocsHint(text: "\(tree.module) returned no entry points.")
            } else if listing.rows.isEmpty {
                DocsHint(text: "No page matches “\(navigation.treeQuery.trimmingCharacters(in: .whitespaces))”.")
            } else {
                GeometryReader { proxy in
                    rows(listing, width: proxy.size.width)
                }
            }
        }
    }

    private func rows(_ listing: ProjectTreeListing, width: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(listing.rows) { row in
                        switch row {
                        case .group(let group):
                            ProjectTreeGroupRow(row: group, isFiltered: listing.shownPages != listing.totalPages) { toggle(group.id) }
                        case .page(let page):
                            ProjectTreePageRow(
                                row: page, isPicked: navigation.treePageID == page.id, width: width,
                                pick: { navigation.treePageID = navigation.treePageID == page.id ? nil : page.id },
                                openFeature: { open($0) },
                                source: page.page.file.map { project.mainCheckout.appendingPathComponent($0) },
                                openSource: { openDocsFile($0) })
                        }
                    }
                }
                .padding(AppShellTokens.paddingL)
            }
            // Coming back to the page: the picked row is where the list opens.
            .onAppear {
                if let picked = navigation.treePageID { proxy.scrollTo("p:" + picked, anchor: .center) }
            }
        }
    }

    private func toggle(_ group: String) {
        // While a filter is on every group with a hit is open; folding one would hide hits.
        guard ProjectTreeListing.isUnfiltered(navigation.treeQuery) else { return }
        if navigation.toggledTreeGroups.contains(group) {
            navigation.toggledTreeGroups.remove(group)
        } else {
            navigation.toggledTreeGroups.insert(group)
        }
    }

    /// The Features tool window, on that feature (its last tab).
    private func open(_ feature: ProjectTreeFeature) {
        openDocsLink(DocsLink(projectID: project.id, path: "\(folder)/features/\(feature.id)"))
    }
}

/// The page's top bar: the counts, the filter, fold / unfold all, Reload.
private struct ProjectTreeHeader: View {
    @ObservedObject var navigation: ProjectDocsNavigation
    let tree: ProjectTree
    let listing: ProjectTreeListing
    let isLoading: Bool
    let reload: () -> Void

    private var counts: String {
        let entries = "\(listing.entryPoints) entry point\(listing.entryPoints == 1 ? "" : "s")"
        if listing.shownPages != listing.totalPages { return "\(listing.shownPages) of \(listing.totalPages) pages" }
        return "\(entries) · \(listing.totalPages) page\(listing.totalPages == 1 ? "" : "s")"
    }

    var body: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Project tree")
                    .scaledFont(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(counts)
                    .scaledFont(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(1)
            }
            .layoutPriority(1)
            .help("Read from \(tree.module)")
            Spacer(minLength: 0)
            SearchBar(placeholder: "Filter by path, file or feature", text: $navigation.treeQuery)
                .frame(minWidth: 120, idealWidth: 260, maxWidth: 260)
            let filtering = !ProjectTreeListing.isUnfiltered(navigation.treeQuery)
            Button {
                navigation.toggledTreeGroups = ProjectTreeListing.toggledGroups(tree, allOpen: true)
            } label: {
                Image(systemName: "rectangle.expand.vertical")
            }
            .help("Unfold every group")
            .disabled(filtering)
            Button {
                navigation.toggledTreeGroups = ProjectTreeListing.toggledGroups(tree, allOpen: false)
            } label: {
                Image(systemName: "rectangle.compress.vertical")
            }
            .help("Fold every group")
            .disabled(filtering)
            ProjectTreeReloadButton(isLoading: isLoading, reload: reload)
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingM)
    }
}

/// Reload, or a spinner in its place while the module runs.
struct ProjectTreeReloadButton: View {
    let isLoading: Bool
    var title: String?
    let reload: () -> Void

    var body: some View {
        if isLoading {
            ProgressView()
                .controlSize(.small)
                .frame(width: 18, height: 16)
                .help("Reading the routes…")
        } else if let title {
            Button(title, action: reload)
        } else {
            Button(action: reload) { Image(systemName: "arrow.clockwise") }
                .help("Read the pages from the code again")
        }
    }
}
