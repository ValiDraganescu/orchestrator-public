import SwiftUI
import OrchestratorUI

/// First row of the scope card: the current project. Replaces the old
/// projects column — the full list lives in the popover.
struct ProjectPickerRow: View {
    let projects: [MockProjectEntry]
    let current: MockProjectEntry
    let onPick: (MockProjectEntry.ID) -> Void
    let onAction: (String) -> Void

    private var others: [MockProjectEntry] { projects.filter { $0.id != current.id } }

    var body: some View {
        PickerBarRow(
            title: current.name,
            subtitle: current.path,
            help: "Switch project",
            leading: { LetterBadge(letter: current.letter, color: current.color, size: 22) },
            trailing: {
                // Attention from projects you're not looking at.
                WaitingPill(count: others.reduce(0) { $0 + $1.waiting })
                    .help("Agents in other projects are waiting for you")
                // Unread is a dot here (counts are in the popover) so the
                // project name keeps the room.
                if others.contains(where: { $0.unread > 0 }) {
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                        .help("Unread messages in other projects")
                }
            },
            popover: { close in
                ProjectPickerList(projects: projects, currentID: current.id, onPick: {
                    onPick($0)
                    close()
                }, onAction: {
                    close()
                    onAction($0)
                })
            }
        )
        .contextMenu {
            // The old project header's menu moves here.
            Button("Rename\u{2026}") { onAction("Rename project") }
            Divider()
            Button("New Terminal Here") { onAction("New Terminal in project") }
            Button("New Claude Code Terminal Here") { onAction("New Claude in project") }
            Button("New Worktree\u{2026}") { onAction("New Worktree") }
            Divider()
            Menu("Open In") {
                Button("Finder") { onAction("Open in Finder") }
                Button("VS Code") { onAction("Open in VS Code") }
            }
            Divider()
            Button("Close Project", role: .destructive) { onAction("Close project") }
        }
    }
}

/// Popover: type-to-filter project list. ↑/↓ move, Return opens.
struct ProjectPickerList: View {
    let projects: [MockProjectEntry]
    let currentID: MockProjectEntry.ID
    let onPick: (MockProjectEntry.ID) -> Void
    let onAction: (String) -> Void

    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var searchFocused: Bool

    private var filtered: [MockProjectEntry] {
        guard !query.isEmpty else { return projects }
        return projects.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: AppShellTokens.paddingS) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("Switch project\u{2026}", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($searchFocused)
                    .onSubmit(pickHighlighted)
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                Menu {
                    Button("Manual Order") { onAction("Sort: manual") }
                    Button("Name") { onAction("Sort: name") }
                    Button("Recently Used") { onAction("Sort: recent") }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Sort projects")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { index, project in
                            row(project, highlighted: index == highlighted)
                                .id(project.id)
                        }
                        if filtered.isEmpty {
                            Text("No project matches \u{201C}\(query)\u{201D}")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .padding(12)
                        }
                    }
                    .padding(6)
                }
                .onChange(of: highlighted) { _, i in
                    if filtered.indices.contains(i) { proxy.scrollTo(filtered[i].id) }
                }
            }
            .frame(height: 440)
            Divider()
            VStack(spacing: 0) {
                PickerActionRow("Open Project\u{2026}", icon: "folder.badge.plus") { onAction("Open Project…") }
            }
            .padding(6)
        }
        .frame(width: 360)
        .onAppear {
            searchFocused = true
            highlighted = projects.firstIndex { $0.id == currentID } ?? 0
        }
        .onChange(of: query) { _, _ in highlighted = 0 }
    }

    private func move(_ delta: Int) {
        guard !filtered.isEmpty else { return }
        highlighted = min(max(highlighted + delta, 0), filtered.count - 1)
    }

    private func pickHighlighted() {
        guard filtered.indices.contains(highlighted) else { return }
        onPick(filtered[highlighted].id)
    }

    private func row(_ project: MockProjectEntry, highlighted: Bool) -> some View {
        Button { onPick(project.id) } label: {
            HStack(spacing: AppShellTokens.paddingM) {
                LetterBadge(letter: project.letter, color: project.color, size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(project.name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Text(project.path)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 6)
                if let profile = project.profile {
                    Chip(label: profile, color: .secondary, size: .compact)
                }
                WaitingPill(count: project.waiting)
                UnreadPill(count: project.unread)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .opacity(project.id == currentID ? 1 : 0)
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(PickerRowStyle(highlighted: highlighted))
    }
}
