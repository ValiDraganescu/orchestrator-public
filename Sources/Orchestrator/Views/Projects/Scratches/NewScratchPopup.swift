import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorSyntax
import OrchestratorUI

/// Mounted once over the window's sidebar tabs (`ContentView`): shows the
/// current project's New Scratch File popup while it's open (⌥⌘N,
/// `AppState.toggleNewScratch`). Projects tab only.
struct NewScratchHost: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore

    var body: some View {
        ZStack {
            if state.currentTab == .projects, let id = state.selectedRootID, let root = store.findRoot(id) {
                NewScratchOverlay(root: root, workspace: state.workspace(for: root))
                    .id(root.id)
            }
        }
    }
}

/// The dimmed window and the popup. A picked language makes a new scratch
/// and opens it in the picked checkout's file viewer, like JetBrains'
/// New Scratch File.
private struct NewScratchOverlay: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: ProjectWorkspaceUI
    @EnvironmentObject private var state: AppState
    @StateObject private var model = NewScratchModel()

    var body: some View {
        if workspace.scratchOpen {
            ZStack(alignment: .top) {
                Color.black.opacity(0.28)
                    .contentShape(Rectangle())
                    .onTapGesture { close() }
                NewScratchPanel(model: model, onActivate: activate)
                    .padding(.top, 56)
            }
            .background(
                WindowEventMonitor(mask: .keyDown) { event in
                    handleKey(event) ? nil : event
                }
                .frame(width: 0, height: 0)
            )
            .onAppear { model.opened() }
            .onDisappear {
                if workspace.scratchOpen { workspace.scratchOpen = false }
            }
        }
    }

    private func close() {
        workspace.scratchOpen = false
    }

    /// ↑↓ / page keys move, ↵ makes or opens, esc closes. True = handled.
    private func handleKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        guard mods.isEmpty else { return false }
        switch Int(event.keyCode) {
        case 125: model.move(1)
        case 126: model.move(-1)
        case 121: model.move(10)
        case 116: model.move(-10)
        case 36, 76:
            if let row = model.selectedRow { activate(row) }
        case 53: close()
        default: return false
        }
        return true
    }

    private func activate(_ row: NewScratchModel.Row) {
        guard let path = model.activate(row) else { return }
        // Scratches live outside the checkout: the viewer opens them
        // without a tree row, and the editor takes the keyboard.
        let checkout = WorktreeChoices.filesRoot(for: root, scope: state.worktreeScope)
        if state.collapsedContentPane == .files { state.collapsedContentPane = nil }
        workspace.fileTree(for: checkout).show(EditorJump(path: path))
        close()
    }
}

/// The popup: the filter over the languages, then the scratches already
/// made, and a key-hint footer.
///
///   ┌ New Scratch File ─────────────────────────────┐
///   │ ⌕ py                                           │
///   │  ▪ Python                                  .py │
///   │ SCRATCHES ──────────────────────────────────── │
///   │  ▪ scratch_1.py                       2 min ago │
///   └ ↑↓ select  ↵ create  esc close ───────────────┘
private struct NewScratchPanel: View {
    @ObservedObject var model: NewScratchModel
    let onActivate: (NewScratchModel.Row) -> Void

    static let width: CGFloat = 420
    private static let resultsHeight: CGFloat = 380

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("New Scratch File")
                    .scaledFont(.system(size: 12, weight: .semibold))
                Spacer()
                Text("Any extension: type it")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .scaledFont(.system(size: 14, weight: .medium))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                SearchQueryField(text: $model.query, placeholder: "Language or extension", fontSize: 15, selectTick: model.selectQueryTick)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            Divider()
            results
                .frame(height: Self.resultsHeight)
            if let error = model.error {
                Text(error)
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer
        }
        .frame(width: Self.width)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        // Floats over the window, Spotlight style: the system's glass
        // (it brings its own edge and shadow).
        .glassPanel(cornerRadius: 18)
    }

    @ViewBuilder
    private var results: some View {
        if model.rows.isEmpty {
            VStack {
                Spacer()
                Text("No language matches")
                    .scaledFont(.system(size: 13))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                            if index == model.languageCount {
                                sectionHeader("Scratches")
                            }
                            rowView(row).id(row.id)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: model.selection) { _, id in
                    guard let id else { return }
                    proxy.scrollTo(id)
                }
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        HStack(spacing: 8) {
            Text(title.uppercased())
                .scaledFont(.system(size: 10, weight: .bold))
                .tracking(0.6)
            VStack { Divider() }
        }
        .foregroundStyle(AppShellTokens.secondaryInk)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private func rowView(_ row: NewScratchModel.Row) -> some View {
        let selected = row.id == model.selection
        let name: String
        let detail: String
        let iconName: String
        switch row {
        case .language(let lang):
            name = lang.name
            detail = "." + lang.ext
            iconName = "scratch." + lang.ext
        case .scratch(let scratch):
            name = scratch.name
            detail = scratch.modified.formatted(.relative(presentation: .named))
            iconName = scratch.name
        }
        let icon = FileTreeModel.icon(forName: iconName, isDirectory: false)
        return HStack(spacing: 8) {
            Image(systemName: icon.symbol)
                .scaledFont(.system(size: 11))
                .foregroundStyle(selected ? Color.white : icon.color)
                .frame(width: 16)
            Text(name)
                .scaledFont(.system(size: 12.5))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(detail)
                .scaledFont(.system(size: 11, design: .monospaced))
                .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? Color.accentColor : Color.clear)
        )
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onTapGesture {
            model.selection = row.id
            if NSApp.currentEvent?.clickCount == 2 { onActivate(row) }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            keyHint("↑↓", "select")
            keyHint("↵", model.selectedRow.map { if case .scratch = $0 { "open" } else { "create" } } ?? "create")
            keyHint("esc", "close")
            Spacer(minLength: 12)
            Text(footerText)
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.05), in: Rectangle())
    }

    private var footerText: String {
        switch model.selectedRow {
        case .language(let lang)?: return "↵ makes a new .\(lang.ext) scratch"
        case .scratch(let scratch)?: return scratch.path
        case nil: return ""
        }
    }

    private func keyHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .scaledFont(.system(size: 10, design: .monospaced))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.12)))
            Text(label)
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
    }
}

/// File ▸ New Scratch File (⌥⌘N). ⌘ plus ⌥ leaves it to the menu even
/// while a terminal has the keyboard.
struct NewScratchMenuItem: View {
    @ObservedObject var state: AppState

    var body: some View {
        Button("New Scratch File…") { state.toggleNewScratch() }
            .keyboardShortcut("n", modifiers: [.command, .option])
            .disabled(!state.hasCurrentRoot)
    }
}
