import OrchestratorProjectDocs
import SwiftUI

/// Keeps `ProjectTreeStore.hasModule` current for one project, so the Library can decide in
/// `body` whether to list the Project tree without reading a file there: the profile is read
/// off main when the docs become ready and each time something under them changes.
/// Zero-size; put it in a `.background`.
struct ProjectTreeProbe: View {
    let projectID: UUID
    @EnvironmentObject private var store: ProjectDocsStore
    @EnvironmentObject private var trees: ProjectTreeStore

    private struct Key: Equatable {
        let docs: URL?
        /// The docs' state is known (so "no docs" is a fact, not "not read yet").
        let known: Bool
        let revision: Int
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .task(id: Key(docs: store.docs(of: projectID), known: store.states[projectID] != nil,
                          revision: store.revision(of: projectID))) {
                if let docs = store.docs(of: projectID) {
                    await trees.noteProfile(projectID: projectID, docs: docs)
                } else if store.states[projectID] != nil {
                    trees.forget(projectID)
                }
            }
    }
}
