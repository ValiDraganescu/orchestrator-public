import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// Popover anchored to the **Branch bar**'s gear icon (PRD_26 TASK_6).
/// Hosts `DefaultBranchPickerSection` (the Orchestrator-default branch
/// new worktrees fork from) and `WorkerIntegrationSection` (what a
/// manager agent does with an accepted worker's branch).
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
            WorkerIntegrationSection(root: root, store: store)
                .padding([.horizontal, .bottom], 10)
        }
        .frame(width: 320)
    }
}
