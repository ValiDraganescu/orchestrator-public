import SwiftUI

/// Shared state of the single-sidebar prototype: current project, and
/// per project the worktree scope and the selected row (both would be
/// persisted per `RootProject` in the app).
@MainActor
final class SingleSidebarModel: ObservableObject {
    @Published var projectID: MockProjectEntry.ID = SingleSidebarMock.bookings.id
    @Published var scopes: [MockProjectEntry.ID: WorktreeScope] = [
        SingleSidebarMock.bookings.id: .worktree("navigation"),
    ]
    @Published var selections: [MockProjectEntry.ID: String] = [
        SingleSidebarMock.bookings.id: "navigation",
    ]
    @Published var lastAction: String?

    var project: MockProjectEntry {
        SingleSidebarMock.projects.first { $0.id == projectID } ?? SingleSidebarMock.bookings
    }

    var scope: Binding<WorktreeScope> {
        let id = projectID
        return Binding(get: { self.scopes[id] ?? .all }, set: { self.scopes[id] = $0 })
    }

    var selection: String? {
        get { selections[projectID] }
        set { selections[projectID] = newValue }
    }

    var selectedAgent: MockAgent? {
        guard let id = selection else { return nil }
        return project.agents.first { $0.id == id }
    }
}
