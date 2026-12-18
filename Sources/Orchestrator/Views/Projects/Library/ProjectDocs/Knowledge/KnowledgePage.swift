import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The Knowledge tool window: the documents by area with a ranked search on the left; the picked
/// document (header, rendered Markdown, Linked from), the Problems view or the Analytics page
/// (`Analytics/`) on the right.
/// Everything the operator picks is in `ProjectDocsNavigation`.
struct KnowledgePage: View {
    let project: RootProject
    let docs: URL
    @EnvironmentObject private var store: ProjectDocsStore

    var body: some View {
        KnowledgePageBody(projectID: project.id, docs: docs, navigation: store.navigation(for: project.id),
                          revision: store.revision(of: project.id))
    }
}

private struct KnowledgePageBody: View {
    let projectID: UUID
    let docs: URL
    @ObservedObject var navigation: ProjectDocsNavigation
    let revision: Int
    @EnvironmentObject private var store: ProjectDocsStore
    @Environment(\.openDocsLink) private var openDocsLink
    @State private var snapshot: KnowledgeSnapshot?
    /// Goes up with every snapshot, so a search runs again over new documents.
    @State private var generation = 0
    /// The search results; nil while the search field is empty.
    @State private var hits: [KnowledgeSnapshot.Row]?

    private struct SearchKey: Equatable {
        let query: String
        let generation: Int
    }

    private var query: String { navigation.knowledgeQuery.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        HStack(spacing: 0) {
            KnowledgeSideList(navigation: navigation, snapshot: snapshot, docs: docs, hits: query.isEmpty ? nil : hits)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: revision) {
            let docs = self.docs
            let loaded = await Task.detached(priority: .userInitiated) { KnowledgeSnapshot.load(docs: docs) }.value
            guard !Task.isCancelled else { return }
            snapshot = loaded
            generation += 1
        }
        .task(id: SearchKey(query: query, generation: generation)) {
            let query = self.query
            guard !query.isEmpty, let snapshot else {
                if hits != nil { hits = nil }
                return
            }
            // Typing: wait for a pause, then rank off the main actor.
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) { snapshot.hits(query) }.value
            guard !Task.isCancelled else { return }
            hits = found
        }
    }

    @ViewBuilder
    private var detail: some View {
        if navigation.showsKnowledgeAnalytics {
            KnowledgeAnalyticsPage(projectID: projectID, docs: docs, navigation: navigation, revision: revision)
        } else if let snapshot {
            if navigation.showsKnowledgeProblems {
                KnowledgeProblemsView(snapshot: snapshot) { slug in
                    navigation.showKnowledge(document: slug)
                }
            } else if let slug = navigation.knowledgeSlug {
                if let document = snapshot.document(slug),
                   let url = store.pageURL(projectID: projectID, docsPath: "knowledge/\(slug).md") {
                    KnowledgeDocumentView(document: document, snapshot: snapshot, pageURL: url,
                                          file: KnowledgeBase(docs: docs).folder.appendingPathComponent(slug + ".md"),
                                          revision: revision, anchor: navigation.pendingAnchor) { openDocsLink($0) }
                        .id(slug)
                } else {
                    DocsHint(text: "No document \(slug).md in the knowledge base.")
                }
            } else {
                DocsHint(text: snapshot.documents.isEmpty
                    ? "No knowledge documents yet. Agents add them with docs_kb_new (knowledge/<slug>.md)."
                    : "\(snapshot.documents.count) documents in \(snapshot.areas.count) areas. Pick one, or search.")
            }
        } else {
            DocsHint(text: "Reading the knowledge base…")
        }
    }
}
