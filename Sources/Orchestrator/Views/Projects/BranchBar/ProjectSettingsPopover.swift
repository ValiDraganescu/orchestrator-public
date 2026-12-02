import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// Popover anchored to the **Branch bar**'s gear icon (PRD_26 TASK_6).
/// Hosts the migrated `DefaultBranchPickerSection` — the
/// Orchestrator-default branch the kanban play-button forks new
/// worktrees from. No other content in TASK_6; TASK_7 layers the
/// pin-guard refusal on top, and TASK_8 removes the matching
/// info-pane Settings tab.
///
/// The picker writes `root.defaultBranch` immediately on selection —
/// no commit/cancel buttons. Click-outside dismissal is provided by
/// the `.popover` modifier in `BranchBar` (NSPopover semantics on
/// macOS).
struct ProjectSettingsPopover: View {
    @ObservedObject var root: RootProject
    let store: TerminalStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DefaultBranchPickerSection(root: root, store: store)
                .padding(10)
        }
        .frame(width: 320)
    }
}
