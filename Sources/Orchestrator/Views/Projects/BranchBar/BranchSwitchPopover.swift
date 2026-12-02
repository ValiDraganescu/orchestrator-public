import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// Popover anchored to the BranchBar capsule. Lists `root.localBranches`
/// flat, marks the current branch with ✓, badges the default branch.
/// Refuses the switch when the working tree is dirty (banner header,
/// all rows disabled).
///
/// Picking a row runs `git checkout <branch>` off-main; success
/// refreshes both branch caches and dismisses; failure surfaces git's
/// stderr inline and keeps the popover open.
///
/// Render safety: dirty-probe + checkout + cache refreshes all run on
/// `Task.detached`; this view's `body` never touches `Process`.
/// No `-f`, no `--detach`, no `git stash` — see PRD_26 ADR-0003.
struct BranchSwitchPopover: View {
    @ObservedObject var root: RootProject
    let onDismiss: () -> Void

    /// Tri-state cache of "is the working tree dirty?" for the
    /// lifetime of this popover open. `nil` while the probe is in
    /// flight (rows disabled to avoid an over-eager click before we
    /// know); resolved to a bool once `git status --porcelain`
    /// returns.
    @State private var dirty: Bool?
    /// Branch currently being checked out, if any. Used to disable
    /// rows during the off-main checkout so a second click can't
    /// fire another `git checkout` before the first finishes.
    @State private var checkingOut: String?
    /// Last `git checkout` stderr, surfaced inline when non-nil.
    @State private var lastError: String?
    /// The rows' natural height. The scroll view takes it, up to
    /// `maxListHeight`: a bare `.frame(maxHeight:)` let the popover size
    /// the scroll view to its minimum, about one row.
    @State private var listHeight: CGFloat = 0
    private static let maxListHeight: CGFloat = 520

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let dirty, dirty {
                dirtyBanner
                Divider()
            }
            branchList
            if let lastError, !lastError.isEmpty {
                Divider()
                errorBanner(lastError)
            }
        }
        .frame(minWidth: 240, maxWidth: 320)
        .padding(.vertical, 4)
        .onAppear(perform: probeDirty)
    }

    private var dirtyBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .scaledFont(.system(size: 10, weight: .semibold))
                .foregroundStyle(.orange)
            Text("Working tree has uncommitted changes — cannot switch.")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "xmark.octagon.fill")
                .scaledFont(.system(size: 10, weight: .semibold))
                .foregroundStyle(.red)
            Text(message)
                .scaledFont(.system(size: 11, design: .monospaced))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var branchList: some View {
        if root.localBranches.isEmpty {
            Text("No local branches.")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(root.localBranches, id: \.self) { branch in
                        row(for: branch)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: listHeight > 0 ? min(listHeight, Self.maxListHeight) : nil)
        }
    }

    private func row(for branch: String) -> some View {
        let isCurrent = (root.currentBranch == branch)
        let isDefault = (root.defaultBranch == branch)
        let isDirty = (dirty ?? true)
        let isBusy = (checkingOut != nil)
        let disabled = isDirty || isBusy || isCurrent
        return Button {
            attemptCheckout(branch)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isCurrent ? "checkmark" : "circle")
                    .scaledFont(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isCurrent ? Color.accentColor : AppShellTokens.tertiaryInk)
                    .frame(width: 12)
                Text(branch)
                    .scaledFont(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if isDefault {
                    defaultBadge
                }
                Spacer()
                if checkingOut == branch {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled && !isCurrent ? 0.75 : 1.0)
    }

    private var defaultBadge: some View {
        Text("default")
            .scaledFont(.system(size: 9, weight: .semibold))
            .tracking(0.4)
            .foregroundStyle(AppShellTokens.secondaryInk)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
    }

    // MARK: - Off-main side effects

    /// One-shot dirty probe scheduled on `onAppear`. Caches the
    /// result for the lifetime of the popover open — the user can't
    /// realistically dirty the tree while the popover is up, and
    /// re-probing on every render would whip @State.
    private func probeDirty() {
        guard dirty == nil else { return }
        let cwd = root.cwd
        Task.detached {
            let d = Worktrees.isWorkingTreeDirty(repoPath: cwd)
            await MainActor.run { self.dirty = d }
        }
    }

    private func attemptCheckout(_ branch: String) {
        guard checkingOut == nil else { return }
        guard root.currentBranch != branch else { return }
        if dirty ?? true { return }
        checkingOut = branch
        lastError = nil
        let cwd = root.cwd
        Task.detached {
            let result = Worktrees.checkout(repoPath: cwd, branch: branch)
            await MainActor.run {
                self.checkingOut = nil
                if result.exit == 0 {
                    root.refreshCurrentBranch()
                    root.refreshLocalBranches()
                    onDismiss()
                } else {
                    let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    let stdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.lastError = stderr.isEmpty ? (stdout.isEmpty ? "git checkout failed (exit \(result.exit))" : stdout) : stderr
                }
            }
        }
    }
}
