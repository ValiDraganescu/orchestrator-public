import AppKit
import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The Artifacts tool window: the project's artifacts (`<docs>/artifacts/<slug>/`, written by
/// agents through the `artifact_*` tools), and the open one's page with its data. The open
/// artifact is the project's (`ProjectDocsNavigation.artifactSlug`), so leaving the project and
/// coming back shows it again. Open in Window gives a data-heavy page room.
struct ArtifactsPanel: View {
    @ObservedObject var root: RootProject
    @EnvironmentObject private var store: ProjectDocsStore

    var body: some View {
        let navigation = store.navigation(for: root.id)
        VStack(alignment: .leading, spacing: 0) {
            ArtifactsHeader(root: root, navigation: navigation)
            ProjectDocsGate(project: root, page: .features) { docs in
                ArtifactsContent(root: root, docs: docs, navigation: navigation)
            }
        }
    }
}

/// The header: the open artifact's title with its controls, or the list's count.
private struct ArtifactsHeader: View {
    @ObservedObject var root: RootProject
    @ObservedObject var navigation: ProjectDocsNavigation
    @EnvironmentObject private var store: ProjectDocsStore

    var body: some View {
        ToolWindowHeader(window: .artifacts, subtitle: navigation.artifactSlug ?? "") {
            if let slug = navigation.artifactSlug, case .ready(let docs) = store.states[root.id] {
                HStack(spacing: AppShellTokens.paddingXS) {
                    headerButton("list.bullet", "All artifacts") { navigation.artifactSlug = nil }
                    headerButton("macwindow", "Open in Window") {
                        ArtifactWindows.open(projectID: root.id, slug: slug, docs: docs, roots: store.pageRoots,
                                             revision: { [weak store] in store?.revision(of: root.id) ?? 0 })
                    }
                    headerButton("folder", "Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([ArtifactCatalog(docs: docs).folder(of: slug)])
                    }
                }
            }
        }
    }

    private func headerButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .scaledFont(.system(size: 11))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(AppShellTokens.secondaryInk)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The list, or the open artifact's page.
private struct ArtifactsContent: View {
    let root: RootProject
    let docs: URL
    @ObservedObject var navigation: ProjectDocsNavigation
    @EnvironmentObject private var store: ProjectDocsStore
    @State private var artifacts: [ArtifactSummary]?

    var body: some View {
        Group {
            if let slug = navigation.artifactSlug, artifacts == nil || artifacts?.contains(where: { $0.slug == slug }) == true {
                ArtifactPage(projectID: root.id, slug: slug, docs: docs, roots: store.pageRoots, revision: store.revision(of: root.id))
                    .id(slug)
            } else if let artifacts {
                if artifacts.isEmpty {
                    EmptyState(icon: "macwindow", iconSize: 32, iconColor: Color.secondary.opacity(0.5),
                               title: "No artifacts yet",
                               message: "Ask an agent for one: a page over its own SQLite database, in the docs folder (artifacts/). The agent changes the data, not the page.") { EmptyView() }
                } else {
                    list(artifacts)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: store.revision(of: root.id)) {
            let docs = self.docs
            artifacts = await Task.detached(priority: .userInitiated) { ArtifactCatalog(docs: docs).list() }.value
        }
    }

    private func list(_ artifacts: [ArtifactSummary]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(artifacts) { artifact in
                    ArtifactRow(artifact: artifact) { navigation.artifactSlug = artifact.slug }
                        .contextMenu {
                            Button("Open") { navigation.artifactSlug = artifact.slug }
                            Button("Open in Window") {
                                ArtifactWindows.open(projectID: root.id, slug: artifact.slug, docs: docs, roots: store.pageRoots,
                                                     revision: { [weak store] in store?.revision(of: root.id) ?? 0 })
                            }
                            Divider()
                            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([artifact.folder]) }
                            Button("Copy Path") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(artifact.folder.path, forType: .string)
                            }
                        }
                }
            }
            .padding(AppShellTokens.paddingM)
        }
    }
}

private struct ArtifactRow: View {
    let artifact: ArtifactSummary
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: AppShellTokens.paddingS) {
                Image(systemName: artifact.hasPage ? "macwindow" : "exclamationmark.triangle")
                    .scaledFont(.system(size: 13))
                    .foregroundStyle(artifact.hasPage ? AppShellTokens.secondaryInk : Color.orange)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(artifact.title)
                        .scaledFont(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    if !artifact.summary.isEmpty {
                        Text(artifact.summary)
                            .scaledFont(.system(size: 11))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .lineLimit(2)
                    }
                    Text(artifact.hasPage ? artifact.slug : "\(artifact.slug) · no index.html")
                        .scaledFont(.system(size: 10).monospaced())
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            // The docs lists' row (FeatureListRow): a rounded rectangle inset in
            // the list, never a capsule as wide as the card.
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, AppShellTokens.paddingS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(hovering ? 0.06 : 0),
                        in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// One artifact's page under its browser bar (`ArtifactBrowserBar`): the page that is open reloads
/// when the artifact's files change; the address bar's list opens over the top of the page.
struct ArtifactPage: View {
    let projectID: UUID
    let slug: String
    let docs: URL
    let roots: DocsPageRoots
    let revision: Int
    @StateObject private var browser: ArtifactBrowser
    @State private var fileKey = ""

    init(projectID: UUID, slug: String, docs: URL, roots: DocsPageRoots, revision: Int) {
        self.projectID = projectID
        self.slug = slug
        self.docs = docs
        self.roots = roots
        self.revision = revision
        _browser = StateObject(wrappedValue: ArtifactBrowser(projectID: projectID, slug: slug))
    }

    var body: some View {
        let folder = ArtifactCatalog(docs: docs).folder(of: slug)
        VStack(spacing: 0) {
            ArtifactBrowserBar(browser: browser)
            ZStack(alignment: .top) {
                ArtifactWebView(projectID: projectID, slug: slug, roots: roots, browser: browser, fileKey: fileKey)
                ArtifactSuggestions(browser: browser)
            }
        }
        .modifier(ArtifactFileKey(folder: folder, revision: revision, key: $fileKey))
        .task(id: fileKey) {
            let pages = await Task.detached(priority: .utility) { ArtifactPages.list(in: folder) }.value
            if browser.pages != pages { browser.pages = pages }
        }
    }
}
