import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// Modal sheet for cleaning up a worktree (opened from the worktree
/// picker or from a terminal working in it).
/// `WorktreeCleanupSheet`: two paths — **Merge & Cleanup** (clean
/// working tree → fetch → checkout → merge --no-ff → worktree remove →
/// optional branch delete → optional remote delete) and **Delete
/// Without Merging** (force-remove + force-branch-delete). Either way the
/// terminals working in the worktree close with it. Hoisted on
/// `ProjectsDetail` via `state.worktreeCleanupTarget`.
struct WorktreeCleanupSheet: View {
    let target: WorktreeCleanupTarget
    let onDismiss: () -> Void
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var state: AppState

    @State private var deleteBranchAfter: Bool = true
    @State private var deleteRemoteBranchAfter: Bool = false
    /// nil → still probing, false → no remote branch (hide the toggle),
    /// true → remote branch exists.
    @State private var remoteBranchExists: Bool?
    @State private var isWorking: Bool = false
    @State private var errorMessage: String?

    /// Merge target = the project's current `defaultBranch` (ADR-0003).
    /// We resolve it from the live `RootProject` so a user picking a
    /// different default in Project Settings between worktree create and
    /// cleanup is honoured. `nil` here means **Unset** — the merge button
    /// stays disabled (see `body`) and `mergeAndCleanup` would also reject
    /// it with `WTError.defaultBranchUnset` if it ever got that far.
    /// `session.worktreeForkedFrom` is intentionally NOT consulted here:
    /// it's kept on the session as diagnostic info only.
    private var targetBranch: String? {
        let trimmed = parentRoot?.defaultBranch?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    private var parentRoot: RootProject? {
        store.roots.first { $0.cwd == target.rootPath }
    }

    /// Terminals that close with the worktree.
    private var sessions: [TerminalSession] {
        parentRoot?.sessions(inWorktree: target.worktreePath) ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Worktree cleanup")
                .scaledFont(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text("Branch")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text(target.branch ?? "— (detached HEAD)")
                    .scaledFont(.system(.body, design: .monospaced))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Worktree path")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text(target.worktreePath)
                    .scaledFont(.system(.caption, design: .monospaced))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Merge into")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text(targetBranch ?? "—")
                    .scaledFont(.system(.body, design: .monospaced))
                if targetBranch == nil {
                    Text("Project default branch is unset — set one in Project Settings before merging.")
                        .scaledFont(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            let closing = sessions
            if !closing.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Closes")
                        .scaledFont(.caption)
                        .foregroundStyle(AppShellTokens.secondaryInk)
                    Text(closing.map(\.displayTitle).joined(separator: ", "))
                        .scaledFont(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Toggle("Delete worktree branch after merge", isOn: $deleteBranchAfter)

            if remoteBranchExists == true {
                Toggle("Also delete remote branch", isOn: $deleteRemoteBranchAfter)
                    .disabled(!deleteBranchAfter)
                    .help(deleteBranchAfter
                        ? "Runs `git push origin --delete \(target.branch ?? "<branch>")` after the local delete."
                        : "Enable local branch deletion first.")
            }

            if let errorMessage {
                Text(errorMessage)
                    .scaledFont(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button(role: .destructive) {
                    confirmDeleteWithoutMerging()
                } label: {
                    Text("Delete Without Merging")
                }
                .disabled(isWorking || target.branch == nil)
                Spacer()
                Button("Cancel") { onDismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)
                Button(isWorking ? "Working\u{2026}" : "Merge & Cleanup") {
                    runMergeCleanup()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(isWorking
                    || target.branch == nil
                    || targetBranch == nil)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { probeRemoteBranch() }
    }

    private func probeRemoteBranch() {
        guard let branch = target.branch else {
            remoteBranchExists = false
            return
        }
        let repo = target.rootPath
        Task.detached {
            let exists = Worktrees.hasRemoteBranch(repoPath: repo, branch: branch)
            await MainActor.run {
                remoteBranchExists = exists
            }
        }
    }

    private func runMergeCleanup() {
        guard let branch = target.branch else {
            errorMessage = "This worktree has no branch (detached HEAD)."
            return
        }
        // Snapshot the project's current `defaultBranch` (may be nil —
        // `mergeAndCleanup` will reject with `defaultBranchUnset` in that
        // case; the button is also disabled by `targetBranch == nil`).
        let mergeInto = targetBranch
        isWorking = true
        errorMessage = nil

        let remoteDelete = deleteBranchAfter
            && deleteRemoteBranchAfter
            && (remoteBranchExists == true)

        let snapshot = (
            repo: target.rootPath,
            wt: target.worktreePath,
            branch: branch,
            target: mergeInto,
            deleteAfter: deleteBranchAfter,
            deleteRemote: remoteDelete
        )
        let (target, store, state) = (target, store, state)
        Task.detached {
            do {
                try await Worktrees.mergeAndCleanup(
                    repoPath: snapshot.repo,
                    worktreePath: snapshot.wt,
                    branch: snapshot.branch,
                    defaultBranch: snapshot.target,
                    deleteBranchAfter: snapshot.deleteAfter,
                    deleteRemoteBranchAfter: snapshot.deleteRemote,
                    beforeRemoval: {
                        await WorktreeActions.stopWork(in: target, store: store, state: state)
                    }
                )
                await MainActor.run {
                    finish()
                }
            } catch {
                await MainActor.run {
                    show(WorktreeActions.failed(error, target: target, store: store, state: state))
                }
            }
        }
    }

    private func confirmDeleteWithoutMerging() {
        guard WorktreeActions.confirmDeleteWithoutMerging(target, sessions: sessions.count) else { return }
        isWorking = true
        errorMessage = nil
        WorktreeActions.deleteWithoutMerging(target, store: store, state: state) { failure in
            if let failure { show(failure) } else { onDismiss() }
        }
    }

    /// In the sheet while the worktree is still there to act on; as an
    /// alert once it's gone and the sheet has nothing left to offer.
    private func show(_ failure: WorktreeActions.Failure) {
        isWorking = false
        guard failure.worktreeGone else {
            errorMessage = failure.message
            return
        }
        onDismiss()
        DispatchQueue.main.async {
            MainActor.assumeIsolated { WorktreeActions.reportFailure(failure.message) }
        }
    }

    /// Closes the worktree's terminals and refreshes the branch and
    /// worktree lists (PRD_18: the branch may be gone).
    private func finish() {
        WorktreeActions.finish(target, store: store, state: state)
        onDismiss()
    }
}
