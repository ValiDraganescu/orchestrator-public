import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// One-row strip at the top of the Files-mode sidebar showing the
/// Main checkout's current git branch in a chevron-bearing capsule,
/// plus a separated gear icon for Project Settings (TASK_6 will wire
/// the gear; in TASK_5 the action is a no-op stub).
///
/// Tap the capsule → `BranchSwitchPopover` opens anchored to it.
/// `root.currentBranch == nil` renders the literal label `detached`;
/// the popover still operates from a detached HEAD (picking a row
/// attaches HEAD via `git checkout <branch>`).
///
/// Render safety: never spawns `Process` from `body`. The capsule
/// reads `root.currentBranch` (the cache primed by Store.swift on
/// rehydrate / reload and refreshed in `onAppear`); the popover hops
/// off-main for the dirty probe, checkout, and cache refreshes.
struct BranchBar: View {
    @ObservedObject var root: RootProject
    @EnvironmentObject private var store: TerminalStore
    @State private var popoverOpen = false
    @State private var settingsPopoverOpen = false

    var body: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            capsuleButton
            Spacer(minLength: AppShellTokens.paddingS)
            gearButton
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(height: 32)
        // On the glass sidebar: no ground or rule of its own.
        .onAppear { root.refreshCurrentBranch() }
    }

    private var capsuleLabel: String {
        if let branch = root.currentBranch, !branch.isEmpty { return branch }
        return "detached"
    }

    private var capsuleButton: some View {
        Button {
            popoverOpen = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.branch")
                    .scaledFont(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text(capsuleLabel)
                    .scaledFont(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .scaledFont(.system(size: 8, weight: .bold))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 0.5)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Switch branch")
        .solidPopover(isPresented: $popoverOpen, arrowEdge: .bottom) {
            BranchSwitchPopover(root: root, onDismiss: { popoverOpen = false })
        }
    }

    private var gearButton: some View {
        Button {
            settingsPopoverOpen = true
        } label: {
            Image(systemName: "gearshape")
                .scaledFont(.system(size: 12, weight: .regular))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Project settings")
        .solidPopover(isPresented: $settingsPopoverOpen, arrowEdge: .bottom) {
            ProjectSettingsPopover(root: root, store: store)
        }
    }
}
