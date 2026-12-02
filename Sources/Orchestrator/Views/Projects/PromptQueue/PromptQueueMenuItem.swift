import OrchestratorCore
import SwiftUI

/// View ▸ Up Next (⌥⌘U): opens the selected agent's "Up next" panel and
/// puts the caret in its input; again closes it.
struct PromptQueueMenuItem: View {
    @ObservedObject var state: AppState
    let store: TerminalStore

    var body: some View {
        let agent = selectedAgent
        Button("Up Next") {
            guard let agent else { return }
            if agent.promptQueuePanelOpen, agent.view?.window?.firstResponder is PromptTextView {
                agent.promptQueuePanelOpen = false
                agent.view?.window?.makeFirstResponder(agent.view)
            } else {
                agent.promptQueuePanelOpen = true
                agent.promptQueueFocusToken += 1
            }
        }
        .keyboardShortcut("u", modifiers: [.option, .command])
        .disabled(agent == nil)
    }

    /// The agent showing in the Projects tab, if one is.
    private var selectedAgent: TerminalSession? {
        guard state.currentTab == .projects, state.selectedLibraryItem == nil,
              let id = state.selectedSessionID, let session = store.findSession(id),
              session.isClaudeTerminal, !session.isExternal else { return nil }
        return session
    }
}
