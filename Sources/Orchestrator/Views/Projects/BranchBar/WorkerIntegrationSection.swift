import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// Picker that writes `RootProject.workerIntegration`: what a manager
/// agent (`orc-delegate`) does with a worker's worktree branch once it
/// accepts the result. Hosted by `ProjectSettingsPopover`.
struct WorkerIntegrationSection: View {
    @ObservedObject var root: RootProject
    let store: TerminalStore

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            Text("Worker branches")
                .scaledFont(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)

            Picker("", selection: binding) {
                ForEach(WorkerIntegration.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            Text(root.workerIntegration.summary)
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
    }

    private var binding: Binding<WorkerIntegration> {
        Binding(
            get: { root.workerIntegration },
            set: { value in
                guard root.workerIntegration != value else { return }
                root.workerIntegration = value
                store.scheduleSave()
            }
        )
    }
}
