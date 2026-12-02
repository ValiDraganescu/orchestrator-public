import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// The Projects tab's toolbar over the content column: the project picker
/// (`ProjectPickerButton`), then the starred projects as one-click chips,
/// each its own toolbar item so the toolbar gives each its own Liquid
/// Glass capsule (`ToolbarSpacer` splits the shared background). Star a
/// project from the picker; right-click a chip to unstar, drag chips to
/// reorder. ⌃1…⌃9 switch to them in order (`StarredProjectMenuItems`).
/// The chips scroll sideways once they outgrow `width` (the content
/// column's) minus the picker's measured width, which the toolbar can't
/// size by itself.
struct ProjectsToolbar: ToolbarContent {
    @ObservedObject var state: AppState
    @ObservedObject var store: TerminalStore
    let width: CGFloat
    @Binding var pickerWidth: CGFloat

    /// Room for the toolbar's own trailing items and the window controls.
    private static let reserve: CGFloat = 150
    /// The picker's inset inside its toolbar item. Measured in the Lab
    /// (2026-11-10): this puts its capsule's left end on the session tabs'
    /// "+" and the terminal's text (`sheetContentInset` in from the sheet).
    private static let pickerLead: CGFloat = AppShellTokens.sheetContentInset

    var body: some ToolbarContent {
        if state.currentTab == .projects, let id = state.selectedRootID, let root = store.findRoot(id) {
            // The picker draws its own glass, inset from the column's edge so
            // its left end lines up with the session tabs' "+" and the
            // terminal's text under it (`AppShellTokens.sheetContentInset`).
            // The toolbar puts its first item's shared capsule ~2pt from the
            // edge, and a leading `ToolbarSpacer` doesn't move it.
            ToolbarItem(placement: .navigation) {
                ProjectPickerButton(root: root)
                    .padding(.vertical, 6)
                    .glassEffect(.regular.interactive(), in: Capsule())
                    .padding(.leading, Self.pickerLead)
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pickerWidth = $0 }
            }
            .sharedBackgroundVisibility(.hidden)
            if !store.starredRoots.isEmpty {
                ToolbarSpacer(.fixed, placement: .navigation)
                ToolbarItem(placement: .navigation) {
                    StarredProjectsStrip(maxWidth: max(80, width - pickerWidth - Self.reserve))
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { state.toggleSearchEverywhere() } label: {
                    Image(systemName: "magnifyingglass")
                }
                .help("Search Everywhere (press Shift twice)")
            }
        }
    }
}

struct StarredProjectsStrip: View {
    let maxWidth: CGFloat
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore
    /// Bumped on every agent activity change: the chips read sessions
    /// this view doesn't observe.
    @State private var activityTick = 0

    var body: some View {
        let _ = activityTick
        let roots = store.starredRoots
        ReorderableScrollStrip(
            ids: roots.map(\.id.uuidString),
            maxWidth: maxWidth,
            onReorder: { store.setStarOrder($0.compactMap(UUID.init(uuidString:))) }
        ) { raw in
            if let index = roots.firstIndex(where: { $0.id.uuidString == raw }) {
                let root = roots[index]
                StarredProjectChip(root: root, index: index, isCurrent: root.id == state.selectedRootID) {
                    StarredProjects.open(root.id, state: state, store: store)
                }
                .contextMenu {
                    Button("Unstar") { store.setStarred(root.id, false) }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AgentActivityChange.notification)) { _ in
            activityTick &+= 1
        }
    }
}

private struct StarredProjectChip: View {
    @ObservedObject var root: RootProject
    let index: Int
    let isCurrent: Bool
    let action: () -> Void
    @State private var hovering = false
    /// Bumped on every agent activity change: the status reads sessions
    /// this chip doesn't observe, and the strip's own tick doesn't
    /// reliably re-render it.
    @State private var activityTick = 0

    var body: some View {
        let _ = activityTick
        Button(action: action) {
            HStack(spacing: 6) {
                ProjectIconBadge(root: root, size: 21)
                Text(root.displayTitle)
                    .scaledFont(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                    .lineLimit(1)
                    .foregroundStyle(isCurrent ? AppShellTokens.selectedInk : Color.primary)
                SecurityProjectBadge(projectID: root.id)
                StarredProjectStatus(summary: AgentActivitySummary(root.claudeAgents))
            }
            .padding(.leading, 4)
            .padding(.trailing, 9)
            .padding(.vertical, 3)
            // Inside the toolbar item's glass: a lifted platter, not glass.
            .segmentHighlight(isSelected: isCurrent, hovering: hovering)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .onReceive(NotificationCenter.default.publisher(for: AgentActivityChange.notification)) { _ in
            activityTick &+= 1
        }
    }

    private var help: String {
        let summary = AgentActivitySummary(root.claudeAgents)
        var lines = [root.displayCwd]
        if !summary.isEmpty { lines.append(summary.help) }
        if index < 9 { lines.append("\u{2303}\(index + 1)") }
        return lines.joined(separator: "\n")
    }
}

/// The one state worth seeing from the toolbar: agents waiting for you
/// (orange count), else agents at work (spinner + count). A small
/// spinner, not the Team row's mini one: at mini size, grey on the dark
/// toolbar, it read as no indicator at all.
private struct StarredProjectStatus: View {
    let summary: AgentActivitySummary

    var body: some View {
        if summary.waiting > 0 {
            WaitingPill(count: summary.waiting)
        } else if summary.working + summary.background > 0 {
            HStack(spacing: 3) {
                // The native spinner animates in Core Animation: no
                // per-frame main-thread work.
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 14, height: 14)
                Text("\(summary.working + summary.background)")
                    .scaledFont(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.accentColor)
            }
            .allowsHitTesting(false)
        }
    }
}

/// ⌃1…⌃9: the starred projects in strip order (View menu).
struct StarredProjectMenuItems: View {
    @ObservedObject var state: AppState
    @ObservedObject var store: TerminalStore

    var body: some View {
        ForEach(Array(store.starredRoots.prefix(9).enumerated()), id: \.element.id) { index, root in
            Button(root.displayTitle) { StarredProjects.open(root.id, state: state, store: store) }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .control)
        }
    }
}

@MainActor
enum StarredProjects {
    /// Show `id` in the Projects tab, from wherever the user is.
    static func open(_ id: RootProject.ID, state: AppState, store: TerminalStore) {
        state.currentTab = .projects
        state.selectRoot(id, store: store)
    }
}
