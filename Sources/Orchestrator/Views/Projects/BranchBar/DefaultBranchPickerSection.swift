import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// Picker that writes `RootProject.defaultBranch` — the branch the
/// kanban play-button forks new worktrees from. Three readiness states
/// (`.ready` / `.unset` / `.stale`) are surfaced inline so the user
/// always knows whether the next dispatch will succeed.
///
/// Render-cycle safety: this view NEVER calls `Worktrees.localBranches`
/// directly. It only reads `root.localBranches` and triggers
/// `root.refreshLocalBranches()` from `.onAppear` — the refresh hops to
/// a detached task per CLAUDE.md.
///
/// Hosted by `ProjectSettingsPopover` (PRD_26 TASK_6) anchored on the
/// **Branch bar**'s gear icon. Previously lived inside
/// `ProposedSidebarInfoPane`'s Settings tab — TASK_8 will remove that
/// tab once this surface is the canonical location.
struct DefaultBranchPickerSection: View {
    @ObservedObject var root: RootProject
    let store: TerminalStore

    var body: some View {
        let blocking = outstandingWorktrees(in: root)
        let pinned = !blocking.isEmpty
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            Text("Orchestrator-default branch for new worktrees")
                .scaledFont(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)

            Text("Used by the kanban play-button when dispatching a PM run into a fresh worktree. Distinct from the GitHub-default branch and from the git-current branch.")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)

            staleWarning

            pickerRow
                .disabled(pinned)
                .opacity(pinned ? 0.55 : 1.0)

            HStack(spacing: AppShellTokens.paddingS) {
                Text(readinessLabel)
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(readinessColor)
                Spacer()
                if root.defaultBranch != nil {
                    Button("Clear") { clearSelection() }
                        .buttonStyle(.plain)
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .disabled(pinned)
                        .opacity(pinned ? 0.55 : 1.0)
                }
            }

            if pinned {
                pinRefusalBanner(blocking: blocking)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
        .onAppear { root.refreshLocalBranches() }
    }

    /// Refusal banner shown when at least one outstanding worktree
    /// exists. Names every blocking worktree (branch + PM title) and
    /// directs the user to `WorktreeCleanupSheet` — reached from the
    /// sidebar's worktree row context menu — to clear them. The
    /// labelling is delegated to `OrchestratorCore.blockingWorktreeLabels`
    /// so the format is unit-tested in the Core suite.
    private func pinRefusalBanner(blocking: [TerminalSession]) -> some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingXS) {
            HStack(spacing: AppShellTokens.paddingXS) {
                Image(systemName: "lock.fill")
                    .scaledFont(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("Default branch is pinned while worktrees are open.")
                    .scaledFont(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(blockingWorktreeLabels(blocking), id: \.self) { label in
                Text("\u{2022} \(label)")
                    .scaledFont(.system(size: 11, design: .monospaced))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Merge & cleanup or delete each worktree (use the sidebar's Worktree Cleanup sheet) to change the default.")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, AppShellTokens.paddingXS)
    }

    @ViewBuilder
    private var pickerRow: some View {
        if root.localBranches.isEmpty {
            Text("Loading branches\u{2026}")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
        } else {
            Picker("", selection: pickerBinding) {
                Text("\u{2014} none \u{2014}").tag(Optional<String>.none)
                // When a stale branch is configured, surface it inside
                // the menu too — selected but flagged — so the user can
                // see what's currently persisted without losing the
                // value before they pick a replacement.
                if case .stale(let branch) = readiness {
                    Text("\(branch) (not found)").tag(Optional<String>.some(branch))
                }
                ForEach(root.localBranches, id: \.self) { b in
                    Text(b).tag(Optional<String>.some(b))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
    }

    @ViewBuilder
    private var staleWarning: some View {
        if case .stale(let branch) = readiness {
            HStack(spacing: AppShellTokens.paddingXS) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(.orange)
                Text("Configured branch `\(branch)` is no longer present locally. Pick a different branch or clear the selection.")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var pickerBinding: Binding<String?> {
        Binding(
            get: { root.defaultBranch },
            set: { newValue in
                // Consult the pin guard before writing. `.allowedNoop`
                // and `.allowed` proceed; `.refused` drops the write
                // silently — the disabled picker + banner already
                // communicate why the change wouldn't stick.
                switch canChangeDefaultBranch(in: root, to: newValue) {
                case .allowed:
                    root.defaultBranch = newValue
                    store.scheduleSave()
                case .allowedNoop, .refused:
                    return
                }
            }
        )
    }

    private func clearSelection() {
        // Same guard as `pickerBinding.set`. Clearing to `nil` is a
        // write like any other and must respect the pin.
        switch canChangeDefaultBranch(in: root, to: nil) {
        case .allowed:
            root.defaultBranch = nil
            store.scheduleSave()
        case .allowedNoop, .refused:
            return
        }
    }

    private var readiness: DefaultBranchReadiness {
        defaultBranchReadiness(
            defaultBranch: root.defaultBranch,
            localBranches: root.localBranches
        )
    }

    private var readinessLabel: String {
        switch readiness {
        case .ready(let b): return "Ready \u{00B7} \(b)"
        case .unset: return "No branch picked"
        case .stale(let b): return "Stale \u{00B7} \(b) not found"
        }
    }

    private var readinessColor: Color {
        switch readiness {
        case .ready: return .secondary
        case .unset: return .secondary
        case .stale: return .orange
        }
    }
}
