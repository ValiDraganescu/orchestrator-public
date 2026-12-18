import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// Which project's videos the tab shows, like the Pull Requests tab's
/// picker: the project's icon and name, or "No Project" for the videos that
/// aren't about one. A video's agent works among its project's terminals.
struct VideoProjectMenu: View {
    @EnvironmentObject private var store: TerminalStore
    @ObservedObject var studio: VideoStudio

    var body: some View {
        let current = studio.scopeRoot
        Menu {
            Button { studio.setScope(nil) } label: {
                if current == nil { Label("No Project", systemImage: "checkmark") } else { Text("No Project") }
            }
            Divider()
            ForEach(store.orderedRoots) { root in
                Button { studio.setScope(root.id) } label: {
                    if root.id == current?.id { Label(root.displayTitle, systemImage: "checkmark") } else { Text(root.displayTitle) }
                }
            }
        } label: {
            // As on Pull Requests: a plain button menu draws this label as
            // it is (a `.borderlessButton` one drops the badge), and the
            // glass goes on the label (`.buttonStyle(.glass)` stretched the
            // badge's image to fill the row).
            HStack(spacing: 6) {
                if let current {
                    ProjectIconBadge(root: current, size: 18)
                } else {
                    Image(systemName: "film.stack")
                }
                Text(current?.displayTitle ?? "No Project")
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .scaledFont(.system(size: 9, weight: .semibold))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            .scaledFont(.system(size: 12, weight: .semibold))
            .frame(maxWidth: 190, alignment: .leading)
            // One element, so the menu is one button with its items (its
            // three parts were three buttons whose items no one could reach).
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Project: \(current?.displayTitle ?? "No Project")")
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Capsule())
        .menuIndicator(.hidden)
        .fixedSize()
        .help(current.map { "Videos for \($0.displayTitle). Their agents work among its terminals, with its docs, knowledge, features and artifacts." }
              ?? "Videos for no project")
    }
}
