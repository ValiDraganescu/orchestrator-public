import Foundation
import OrchestratorCore
import OrchestratorSecurity

/// Fix / Mitigate with agent (spec §11): a fresh worktree forked from the
/// project's main branch as just fetched (`base.ref`, `origin/main`),
/// seeded like `create_worktree`, and a Claude
/// spawned into it through `TerminalStore.addClaudeChild(ofRoot:inWorktree:…)`
/// (so `ClaudeTerminal.launchCommand` builds the command line) with the brief
/// as its first prompt (which ends in a pull request back into main). The
/// engine decides when; this only does the spawn.
struct SecurityAgentLauncher: SecurityFixLauncher {
    @MainActor static weak var terminals: TerminalStore?

    struct LaunchError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func launch(finding: Finding, cve: CVESummary?, brief: String, mode: SecurityFixMode, base: MainBranchHead) async throws -> UUID {
        guard case .checkout(let projectID, _) = finding.scope else {
            throw LaunchError(message: "This Mac findings have no project to fix in")
        }
        let target: (repo: String, root: RootProject)? = await MainActor.run {
            guard let root = Self.terminals?.findRoot(projectID) else { return nil }
            return (root.cwd, root)
        }
        guard let target else { throw LaunchError(message: "the project is no longer open") }

        let hint = FixBrief.worktreeDirectoryName(vulnID: finding.cveID ?? finding.vulnID, package: finding.package)
        let verb = mode == .fix ? "fix" : "mitigate"
        return try await spawn(projectID: projectID, target: target, hint: hint,
                               title: "\(verb) \(finding.cveID ?? finding.vulnID) · \(finding.package)", brief: brief, base: base, exactName: true)
    }

    /// Upgrade with agent (Project ▸ Security ▸ Outdated): the same spawn.
    func launchUpgrade(projectID: UUID, brief: String, hint: String, title: String, base: MainBranchHead) async throws -> UUID {
        let target: (repo: String, root: RootProject)? = await MainActor.run {
            guard let root = Self.terminals?.findRoot(projectID) else { return nil }
            return (root.cwd, root)
        }
        guard let target else { throw LaunchError(message: "the project is no longer open") }
        // Not exact: a second upgrade of the same packages gets a fresh name.
        return try await spawn(projectID: projectID, target: target, hint: hint, title: title, brief: brief, base: base, exactName: false)
    }

    /// A worktree forked from `base`, seeded, with a Claude whose first
    /// prompt is `brief`.
    private func spawn(projectID: UUID, target: (repo: String, root: RootProject), hint: String, title: String,
                       brief: String, base: MainBranchHead, exactName: Bool) async throws -> UUID {
        let created = try await Task.detached {
            // The commit the report was read from when the fetch failed to
            // move the ref; the ref itself otherwise.
            let created = try Worktrees.create(repoPath: target.repo, hint: hint, base: base.sha == nil ? base.branch : base.ref, exactName: exactName)
            let nodePrefix = Worktrees.detectNodePackageManager(repoPath: created.path)?.installCommand
            return (created, nodePrefix)
        }.value

        return try await MainActor.run {
            guard let terminals = Self.terminals, let root = terminals.findRoot(projectID) else {
                throw LaunchError(message: "the project closed while its worktree was created (\(created.0.path))")
            }
            // Seeded like `create_worktree`: the agent gets the orchestrator MCP server and skills.
            ProjectInitializer.initialize(projectRoot: created.0.path)
            ProjectInitializer.mirrorLocalClaudeFiles(from: target.repo, into: created.0.path)
            root.refreshLocalBranches()
            root.refreshLinkedWorktrees()
            let session = terminals.addClaudeChild(
                ofRoot: root, inWorktree: created.0.path, branch: created.0.branch,
                customTitle: title,
                firstPrompt: brief, startupCommandPrefix: created.1, autoSelect: false)
            return session.id
        }
    }
}
