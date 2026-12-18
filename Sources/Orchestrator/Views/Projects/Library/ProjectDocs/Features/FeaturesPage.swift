import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The Features tool window: the feature list, the picked feature's tabs, and the operator's comments
/// to the agent that owns it. State is `FeaturesModel` over the project's `ProjectDocsNavigation`.
struct FeaturesPage: View {
    let project: RootProject
    let docs: URL
    @EnvironmentObject private var store: ProjectDocsStore
    @Environment(\.featuresServices) private var services

    var body: some View {
        FeaturesPageBody(projectID: project.id, docs: docs, navigation: store.navigation(for: project.id),
                         revision: store.revision(of: project.id), services: services ?? .live)
            .id(docs)
    }
}

/// What fits beside what at a pane width. Every column gives way before the content does,
/// so the page never asks for more than the pane has.
struct FeaturesLayout: Equatable {
    let width: CGFloat

    /// The feature list stays beside the page; narrower, it takes the page's place from a button
    /// in the header until a feature is picked.
    var listBeside: Bool { width >= 620 }
    var listWidth: CGFloat { width >= 980 ? 240 : 190 }
    var contentWidth: CGFloat { listBeside ? width - listWidth : width }
    /// The Comments panel sits beside the page; narrower, it takes the page's place until it is
    /// closed or a comment is picked. (Nothing is laid over a web view.)
    var panelBeside: Bool { contentWidth >= 660 }
    var panelWidth: CGFloat { panelBeside ? 300 : contentWidth }
    /// The feature's status chip sits beside its title.
    var showsStatus: Bool { contentWidth >= 600 }
    /// Mark done / Comment / Comments keep their words; narrower, only their symbols, so the
    /// header fits a docs page beside a terminal.
    var showsButtonLabels: Bool { contentWidth >= 520 }
    /// The thread list of Resolved issues sits beside the thread; narrower, it is a menu.
    func threadsBeside(panelShown: Bool) -> Bool {
        contentWidth - (panelShown && panelBeside ? panelWidth : 0) >= 560
    }
}

private struct FeaturesPageBody: View {
    @StateObject private var model: FeaturesModel
    let revision: Int

    private struct DetailKey: Equatable {
        let feature: String?
        let revision: Int
    }

    init(projectID: UUID, docs: URL, navigation: ProjectDocsNavigation, revision: Int, services: FeaturesServices) {
        _model = StateObject(wrappedValue: FeaturesModel(projectID: projectID, docs: docs, navigation: navigation, services: services))
        self.revision = revision
    }

    private func detail(_ layout: FeaturesLayout) -> some View {
        FeatureDetailView(model: model, layout: layout, revision: revision)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = FeaturesLayout(width: proxy.size.width)
            HStack(spacing: 0) {
                if layout.listBeside {
                    FeatureList(model: model, width: layout.listWidth)
                    Divider()
                    detail(layout)
                } else if model.navigation.showsFeatureList {
                    FeatureList(model: model, width: layout.width, onClose: { model.navigation.showsFeatureList = false })
                } else {
                    detail(layout)
                }
            }
            .onChange(of: layout.panelBeside, initial: true) { _, beside in model.opensPanelOnSave = beside }
        }
        .task(id: revision) { await model.loadRows() }
        .task(id: DetailKey(feature: model.feature?.id, revision: revision)) {
            await model.loadDetail()
            model.showRequestedComment()
        }
        .onChange(of: model.navigation.commentToShow) { _, _ in model.showRequestedComment() }
        .sheet(isPresented: $model.isCreating) { NewFeatureSheet(model: model) }
        .confirmationDialog(
            "Delete comment \(model.pendingDelete?.id ?? "")?",
            isPresented: Binding(get: { model.pendingDelete != nil }, set: { if !$0 { model.pendingDelete = nil } }),
            presenting: model.pendingDelete
        ) { comment in
            Button("Delete", role: .destructive) { Task { await model.delete(comment.id) } }
            Button("Cancel", role: .cancel) { model.pendingDelete = nil }
        } message: { comment in
            Text(comment.replies.isEmpty ? "The comment is removed from comments.json."
                                         : "The comment and its \(comment.replies.count) repl\(comment.replies.count == 1 ? "y" : "ies") are removed from comments.json.")
        }
    }
}
