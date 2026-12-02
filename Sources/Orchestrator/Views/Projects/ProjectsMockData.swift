import Foundation
import SwiftUI

// MARK: - Sidebar item id

/// What can be selected in the proposed sidebar. Note that there is no
/// `.team(...)` case — Team rows write `.terminal(uuidString)` like
/// Terminals rows, so the routing is unified through `TerminalDetail`.
/// The visual difference between Terminals and Team rows lives in the
/// row template (agent badge, presence dot, unread count), not in the
/// destination.
enum SidebarItem: Hashable {
    case none
    case terminal(String)
    /// Run-config name (matches the `RunConfig.name` field and the
    /// on-disk filename stem under `<project>/.orchestrator/runs/`).
    case runConfig(String)
    /// Project-level Runs root — selected when the user clicks the
    /// section header rather than a specific config row. The detail
    /// pane shows the overview.
    case runsRoot
    case prd(String)
    case prdAction
    case agent(String)
    case agentAction
    case command(String)
    case systemPrompt
}

enum InfoMode: String, CaseIterable, Hashable {
    case channel = "Channel"
    case runs = "Run Sessions"
}

// Mock `RunSession` removed — the Runs info pane now drives off real
// `OrchestratorCore.RunSession` instances filtered to the current
// project, see `ProjectsRunsModel`.

// Mock channel inboxes removed — the channel pane now reads
// `Broker.transcript(for:)` keyed by the selected session's UUID.
