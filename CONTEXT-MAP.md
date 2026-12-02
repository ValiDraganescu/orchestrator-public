# Context Map

The Orchestrator repo holds two largely independent product surfaces that share a Swift package and a build pipeline but use different vocabulary, different lifecycles, and different transports.

## Contexts

- [Orchestrator core](./CONTEXT.md) — projects and their session trees, the channel, the personal assistant (voice, reminders), notes, control socket + MCP server.
- [Password manager](./Sources/OrchestratorPasswordManager/CONTEXT.md) — encrypted vault on disk, phone link to the iOS companion, browser extension.
- [Pull request review](./Sources/OrchestratorPullRequests/CONTEXT.md) — GitHub pull requests of a project reviewed by an ordinary agent terminal in a worktree at the PR head; findings, drafts and the review posted through the user's `gh` login.

## Relationships

- **Orchestrator core ↔ Password manager**: same Mac app process, same `state.json` parent directory (under `AppSupportNamespace.name`), but no shared domain types. The password manager's `PasswordControlHandlers` plug into Orchestrator core's `ControlServer` via a factory injection in `OrchestratorApp` — that is the only seam.
- **Orchestrator core ↔ Pull request review**: same seam — `PullRequestCommandHandlers` installed on `ControlServer` by `OrchestratorApp`; the review context uses core's `TerminalStore`, `Worktrees`, `ProjectInitializer` and `AgentEngine` but core knows nothing of PRs or findings. Nothing in it touches the Factory.
- Neither context's terminology should leak into the others. A "Session" in Orchestrator core is a PTY terminal; a "session" in the password manager (if we keep the word) is something else and must be qualified.
