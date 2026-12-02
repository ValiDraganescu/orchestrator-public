import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorSyntax

/// Mounted once over the window's sidebar tabs (`ContentView`): listens
/// for ⇧⇧ and shows the current project's Search Everywhere popup while
/// it's open. Projects tab only.
struct SearchEverywhereHost: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore
    @State private var doubleShift = DoubleShiftDetector()

    var body: some View {
        ZStack {
            if state.currentTab == .projects, let id = state.selectedRootID, let root = store.findRoot(id) {
                SearchEverywhereOverlay(root: root, workspace: state.workspace(for: root))
                    .id(root.id)
            }
        }
        .background(
            WindowEventMonitor(mask: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown]) { event in
                if doubleShift.feed(event) { state.toggleSearchEverywhere() }
                return event
            }
            .frame(width: 0, height: 0)
        )
    }
}

/// The dimmed window and the popup, for one project's picked checkout.
private struct SearchEverywhereOverlay: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: ProjectWorkspaceUI
    @EnvironmentObject private var state: AppState
    /// The view that had the keyboard before the popup: it gets it back
    /// when the popup closes without opening anything.
    @State private var focus = FocusMemory()

    var body: some View {
        if workspace.searchOpen {
            let checkout = WorktreeChoices.filesRoot(for: root, scope: state.worktreeScope)
            let model = workspace.search(for: checkout)
            let choice = WorktreeChoices.choices(for: root).first { WorktreeChoices.filesRoot(for: root, scope: $0.scope) == checkout }
            ZStack(alignment: .top) {
                Color.black.opacity(0.28)
                    .contentShape(Rectangle())
                    .onTapGesture { close() }
                SearchEverywherePanel(
                    model: model,
                    scopeLabel: scopeLabel(checkout: checkout),
                    scopeColor: choice?.color ?? .accentColor,
                    marks: workspace.gitChanges(for: checkout).fileMarks,
                    onActivate: { activate($0, in: model, checkout: checkout) }
                )
                .padding(.top, 56)
            }
            .background(
                WindowEventMonitor(mask: .keyDown) { event in
                    handleKey(event, model: model, checkout: checkout) ? nil : event
                }
                .frame(width: 0, height: 0)
            )
            .onAppear {
                focus.remember()
                let tree = workspace.fileTree(for: checkout)
                model.recentFiles = { [weak tree] in tree?.recentFiles ?? [] }
                model.opened()
            }
            .onDisappear {
                model.closed()
                if workspace.searchOpen { workspace.searchOpen = false }
                focus.restore()
            }
        }
    }

    private func scopeLabel(checkout: String) -> String {
        let name = (root.cwd as NSString).lastPathComponent
        guard checkout != root.cwd else { return name }
        return "\(name) · \((checkout as NSString).lastPathComponent)"
    }

    private func close() {
        workspace.searchOpen = false
    }

    /// ↑↓ / page keys move, ↵ opens, ⇥ cycles the scope tabs, esc closes.
    /// True = handled (swallowed).
    private func handleKey(_ event: NSEvent, model: SearchEverywhereModel, checkout: String) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        guard mods.isEmpty else { return false }
        switch Int(event.keyCode) {
        case 125: model.move(1)
        case 126: model.move(-1)
        case 121: model.move(10)
        case 116: model.move(-10)
        case 36, 76:
            if let row = model.selectedRow { activate(row, in: model, checkout: checkout) }
        case 53: close()
        case 48: model.cycleScope()
        default: return false
        }
        return true
    }

    private func activate(_ row: SearchRow, in model: SearchEverywhereModel, checkout: String) {
        guard case .open(let path, let hit) = model.activate(row) else { return }
        // The file opens beside the selection and the sidebar shows it in
        // the tree, like JetBrains' "Select Opened File".
        state.filesView = .tree
        if state.collapsedContentPane == .files { state.collapsedContentPane = nil }
        let jump = EditorJump(path: path, line: hit?.line, utf16Column: hit?.utf16Column ?? 0, utf16Length: hit?.utf16Length ?? 0)
        workspace.fileTree(for: checkout).reveal(path, jump: jump)
        focus.forget()
        close()
    }
}

/// The first responder from before the popup, held weakly.
private final class FocusMemory {
    private weak var window: NSWindow?
    private weak var responder: NSResponder?

    func remember() {
        window = NSApp.keyWindow
        responder = window?.firstResponder
    }

    func forget() {
        responder = nil
    }

    func restore() {
        guard let window, let responder else { return }
        DispatchQueue.main.async { window.makeFirstResponder(responder) }
        self.responder = nil
    }
}

/// View ▸ Search Everywhere. Double Shift can't be a menu key equivalent,
/// so the title carries it.
struct SearchEverywhereMenuItem: View {
    @ObservedObject var state: AppState

    var body: some View {
        Button("Search Everywhere (\u{21E7}\u{21E7})") { state.toggleSearchEverywhere() }
            .disabled(state.currentTab != .projects)
    }
}
