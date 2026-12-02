import SwiftUI
import OrchestratorUI

/// Sidebar for the **Projects** tab. Shows a list of mock projects so
/// the bottom-bar tab carries a realistic look. Selection drives
/// `ProjectsDetail`.
struct ProjectsSidebar: View {
    @EnvironmentObject private var state: DesignLabState

    var body: some View {
        List(selection: Binding(
            get: { state.selectedProject },
            set: { state.selectedProject = $0 }
        )) {
            ListTopInset()
            ForEach(MockProject.all) { project in
                HStack(spacing: 8) {
                    ProjectBadge(icon: project.icon)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(project.name)
                            .font(.system(size: 13, weight: .medium))
                        Text(project.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if project.unreadCount > 0 {
                        // Cross-project unread badge — surfaces team
                        // activity in projects you're not currently
                        // viewing. Tab-bar badge (Projects tab) will
                        // aggregate these.
                        Text("\(project.unreadCount)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.85)))
                    }
                }
                .tag(Optional(project.id))
            }
        }
        .listStyle(.sidebar)
    }
}

/// Sidebar for the **Sandbox** tab. Hosts the component-gallery
/// sections (Layout, Buttons, Typography, ...). Selection drives
/// `SandboxDetail`'s `switch`.
struct SandboxSidebar: View {
    @EnvironmentObject private var state: DesignLabState

    var body: some View {
        List(selection: Binding(
            get: { state.section },
            set: { if let v = $0 { state.section = v } }
        )) {
            ListTopInset()
            ForEach(DesignSection.allCases) { section in
                Label(section.label, systemImage: section.icon)
                    .tag(Optional(section))
            }
        }
        .listStyle(.sidebar)
    }
}

/// Small leading badge for a project row. Re-uses `RunConfigIcon` so
/// the badge / symbol logic stays in one place.
private struct ProjectBadge: View {
    let icon: RunConfigIcon

    var body: some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 18, height: 18)
        case .badge(let letter, let color):
            LetterBadge(letter: letter, color: color, size: 18)
        }
    }
}
