import SwiftUI
import OrchestratorUI

// MARK: - Content stubs

struct MockTerminal: View {
    let name: String
    var body: some View {
        VStack(spacing: 0) {
            stubHeader(label: name, kind: "Terminal")
            VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                Text("$ swift run Orchestrator")
                    .scaledFont(.system(size: 11, design: .monospaced))
                Text("Building for debugging\u{2026}")
                    .scaledFont(.system(size: 11, design: .monospaced))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text("Build complete! (1.42s)")
                    .scaledFont(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.green)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(AppShellTokens.paddingL)
        }
    }
}

/// Empty workspace state — shown when nothing is selected. Uses the
/// shared `EmptyState` primitive with three spawn CTAs.
struct EmptyProjectView: View {
    var onSpawn: (String) -> Void
    /// Turns the treemap on. `ProjectContentPane.content` passes
    /// `{ state.treemapVisible = true }` — a closure action, not a body write.
    var onTreemap: () -> Void = {}

    var body: some View {
        EmptyState(
            icon: "sparkles.rectangle.stack",
            iconSize: 44,
            iconColor: Color.secondary.opacity(0.5),
            title: "Project workspace",
            message: "No terminal, agent, or document is selected. Start a session below or pick something from the sidebar."
        ) {
            HStack(spacing: AppShellTokens.paddingL) {
                SpawnTile(label: "New Terminal", icon: "terminal", shortcut: "\u{2318}T") {
                    onSpawn("New Terminal Here")
                }
                SpawnTile(label: "New Claude Code Terminal", icon: "sparkle", shortcut: "\u{2318}\u{21E7}T") {
                    onSpawn("New Claude Code Terminal Here")
                }
                SpawnTile(label: "New Worktree\u{2026}", icon: "arrow.triangle.branch") {
                    onSpawn("New Worktree Claude Code Terminal")
                }
                SpawnTile(label: "Treemap", icon: "rectangle.3.group", shortcut: "\u{2325}\u{2318}T") {
                    onTreemap()
                }
            }
        }
    }
}

/// "All PRDs" index — every PRD for the project, with status, last
/// edited timestamp, and a toggle to surface archived (done) PRDs.
struct MockPRDIndexView: View {
    var onOpenPRD: (String) -> Void
    @State private var showDone = false
    @State private var query = ""

    private struct Entry: Identifiable {
        let id = UUID()
        let title: String
        let status: Status
        let updated: String
        let kind: Kind
        enum Status { case active, done }
        enum Kind { case prd, fix }
    }

    private let entries: [Entry] = [
        Entry(title: "Run configurations (IntelliJ-style)", status: .active, updated: "1h ago", kind: .prd),
        Entry(title: "iOS app skeleton (vault rebuild)", status: .active, updated: "2d ago", kind: .prd),
        Entry(title: "Worktree branch picker filter", status: .active, updated: "3d ago", kind: .fix),
        Entry(title: "Native MCP server stability", status: .active, updated: "5d ago", kind: .prd),
        Entry(title: "Password vault sync", status: .done, updated: "12d ago", kind: .prd),
        Entry(title: "Browser extension MV3 port", status: .done, updated: "3w ago", kind: .prd)
    ]

    private var filtered: [Entry] {
        entries.filter { entry in
            let matchesStatus = showDone ? entry.status == .done : entry.status == .active
            let matchesQuery = query.isEmpty || entry.title.localizedCaseInsensitiveContains(query)
            return matchesStatus && matchesQuery
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            stubHeader(label: "PRDs", kind: "Index")
            header
            Divider().opacity(0.5)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(filtered) { entry in
                        entryRow(entry)
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            SearchBar(placeholder: "Search PRDs\u{2026}", text: $query)
            Toggle(isOn: $showDone) {
                Label("Done", systemImage: "checkmark.seal")
                    .scaledFont(.system(size: 11))
            }
            .toggleStyle(.button)
            .controlSize(.small)
            Spacer()
            Button {
                // mockup-only
            } label: {
                Label("New PRD\u{2026}", systemImage: "plus")
                    .scaledFont(.system(size: 11))
            }
            .controlSize(.small)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
    }

    private func entryRow(_ entry: Entry) -> some View {
        Button {
            onOpenPRD(entry.title)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: kindIcon(entry.kind))
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title)
                        .scaledFont(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                    Text("Updated \(entry.updated)")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                Spacer()
                Chip(
                    label: entry.status == .active ? "Active" : "Done",
                    color: entry.status == .active ? .green : .secondary
                )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .overlay(Divider().opacity(0.35), alignment: .bottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func kindIcon(_ kind: Entry.Kind) -> String {
        switch kind {
        case .prd: return "doc.text"
        case .fix: return "wrench.adjustable"
        }
    }
}

struct MockMarkdownDoc: View {
    let title: String
    let kind: String
    var body: some View {
        VStack(spacing: 0) {
            stubHeader(label: title, kind: kind)
            VStack(alignment: .leading, spacing: 10) {
                Text(title).scaledFont(.title3).bold()
                Text("This is a placeholder for the \(kind) detail view that the real Orchestrator app renders when this entity is selected. The two-zone sidebar redesign does not change which detail view is shown \u{2014} only how the entity is discovered in the tree.")
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .scaledFont(.callout)
                Divider().padding(.vertical, AppShellTokens.paddingXS)
                Text("# Heading").scaledFont(.system(size: 13, design: .monospaced))
                Text("Body paragraph rendered through the project's existing MarkdownRenderer.").scaledFont(.system(size: 12, design: .monospaced)).foregroundStyle(AppShellTokens.secondaryInk)
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(AppShellTokens.paddingXL)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

func stubHeader(label: String, kind: String) -> some View {
    HStack {
        Text(label).scaledFont(.system(size: 12, weight: .semibold))
        Text("\u{00B7}").foregroundStyle(AppShellTokens.tertiaryInk)
        Text(kind).scaledFont(.system(size: 12)).foregroundStyle(AppShellTokens.secondaryInk)
        Spacer()
    }
    .padding(.horizontal, AppShellTokens.paddingL)
    .padding(.vertical, AppShellTokens.paddingS)
    .background(AppShellTokens.dividerOverlay, in: Rectangle())
    .overlay(Divider(), alignment: .bottom)
}

// MARK: - Badge helper

struct BadgeIcon: View {
    let icon: RunConfigIcon
    let size: CGFloat

    var body: some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name)
                .scaledFont(.system(size: size * 0.55, weight: .semibold))
                .frame(width: size, height: size)
        case .badge(let letter, let color):
            LetterBadge(letter: letter, color: color, size: size)
        }
    }
}
