import OrchestratorCore
import SwiftUI

/// View ▸ Issues (⌥⌘I) and View ▸ Treemap (⌥⌘T), the tool windows with a
/// shortcut: each opens its window in the ribbon's panel, or collapses it.
struct ToolWindowMenuItems: View {
    @ObservedObject var state: AppState
    let store: TerminalStore

    var body: some View {
        ForEach(ToolWindow.allCases.filter { $0.shortcut != nil }) { window in
            Button(window.title) {
                state.toggleToolWindow(window)
            }
            .keyboardShortcut(window.shortcut ?? " ", modifiers: [.option, .command])
            .disabled(!available(window))
        }
    }

    private func available(_ window: ToolWindow) -> Bool {
        guard state.currentTab == .projects else { return false }
        return window != .issues || showsAgent
    }

    /// An in-app agent is selected in the Projects tab.
    private var showsAgent: Bool {
        guard let id = state.selectedSessionID, let session = store.findSession(id) else { return false }
        return session.isClaudeTerminal && !session.isExternal && !session.isLibraryAgent
    }
}
