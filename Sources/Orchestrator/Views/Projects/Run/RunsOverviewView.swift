import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// Project-level "Runs" overview. Shown when the user clicks the Runs
/// section header rather than a specific config row — lists every
/// configured run with a status pill, and lets them focus a run in the
/// info pane below or jump into the detail editor.
struct RunsOverviewView: View {
    let projectPath: String
    let runs: [RunSession]
    @Binding var focusedRunID: UUID?
    @EnvironmentObject private var configStore: RunConfigStore
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            content
                .contentSheet()
                .padding([.horizontal, .bottom], AppShellTokens.paddingM)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        HStack {
            Image(systemName: "play.rectangle")
                .foregroundStyle(AppShellTokens.secondaryInk)
            Text("Runs")
                .scaledFont(.headline)
            Spacer()
            Button {
                state.runConfigEditTarget = .new(projectPath: projectPath)
            } label: {
                Label("New Configuration\u{2026}", systemImage: "plus")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        // On the window's ground; its buttons are the system's glass.
        .buttonStyle(.glass)
    }

    @ViewBuilder
    private var content: some View {
        let configs = configStore.listRefs(inProject: projectPath)
        if configs.isEmpty {
            VStack(spacing: AppShellTokens.paddingM) {
                Image(systemName: "play.circle")
                    .scaledFont(.system(size: 36))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                Text("No run configurations")
                    .scaledFont(.system(size: 13, weight: .semibold))
                Text("Add one to start running dev / test / build commands without leaving the project.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Button {
                    state.runConfigEditTarget = .new(projectPath: projectPath)
                } label: {
                    Label("New Run Configuration\u{2026}", systemImage: "plus")
                        .padding(.horizontal, AppShellTokens.paddingM)
                        .padding(.vertical, AppShellTokens.paddingXS)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                    ForEach(configs, id: \.ref.id) { entry in
                        overviewRow(entry: entry)
                    }
                }
                .padding(14)
            }
        }
    }

    @ViewBuilder
    private func overviewRow(entry: (ref: RunConfigRef, config: RunConfig)) -> some View {
        let run = runs.first { $0.configName == entry.config.name }
        RunSessionStatusObserver(run: run) {
            Button {
                state.selectRunConfig(entry.config.name)
            } label: {
                HStack(spacing: AppShellTokens.paddingM) {
                    RunStatusDot(status: run?.status ?? .idle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.config.name)
                            .scaledFont(.system(size: 13, weight: .semibold))
                        Text(entry.config.command)
                            .scaledFont(.system(size: 11, design: .monospaced))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .lineLimit(1)
                    }
                    Spacer()
                    if let run, run.status != .idle {
                        Button {
                            focusedRunID = run.id
                        } label: {
                            Label("View Output", systemImage: "rectangle.split.2x1")
                                .labelStyle(.iconOnly)
                                .foregroundStyle(AppShellTokens.secondaryInk)
                        }
                        .buttonStyle(.plain)
                        .help("Focus this run in the output pane")
                    }
                }
                .padding(AppShellTokens.paddingM)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
