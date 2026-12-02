import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// The files bar's git button: a click refreshes the git status, its menu
/// also pulls from the upstream with local changes stashed and re-applied
/// (`GitChangesModel.pull`, `GitPull`).
struct GitActionsMenu: View {
    @ObservedObject var changes: GitChangesModel

    var body: some View {
        Menu {
            Button("Refresh Git Status") { changes.refresh() }
            if changes.set.isRepo {
                Divider()
                Button(pullTitle) { changes.pull() }
                    .disabled(changes.pulling)
            }
        } label: {
            if changes.pulling {
                // A native spinner animates in Core Animation, not per frame.
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "arrow.clockwise")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .rotationEffect(.degrees(changes.refreshing ? 360 : 0))
                    .animation(.linear(duration: 0.6), value: changes.refreshing)
            }
        } primaryAction: {
            changes.refresh()
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(changes.pulling ? "Pulling…" : "Refresh git status; the menu also pulls from the remote")
    }

    private var pullTitle: String {
        var title = "Pull from Remote"
        if let behind = changes.set.behind, behind > 0 { title += " (\(behind) behind)" }
        if !changes.set.changes.isEmpty { title += ", Stashing Local Changes" }
        return title
    }
}

/// The last pull's outcome, under the files bar until dismissed. A clean
/// pull clears itself after a few seconds; a problem stays.
struct GitPullOutcomeLine: View {
    @ObservedObject var changes: GitChangesModel

    var body: some View {
        if let outcome = changes.pullOutcome {
            let summary = outcome.summary
            HStack(alignment: .top, spacing: AppShellTokens.paddingS) {
                Image(systemName: summary.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(summary.isProblem ? AppShellTokens.warningDot : GitColors.added)
                Text(summary.text)
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(summary.isProblem ? AppShellTokens.warningDot : AppShellTokens.secondaryInk)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    changes.pullOutcome = nil
                } label: {
                    Image(systemName: "xmark").scaledFont(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .help("Dismiss")
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 5)
            .task(id: outcome) {
                guard !summary.isProblem else { return }
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled, changes.pullOutcome == outcome { changes.pullOutcome = nil }
            }
        }
    }
}
