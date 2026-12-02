# Pull request review — bounded context

Review GitHub pull requests of an Orchestrator project with a reviewer that is an ordinary agent terminal, and post the result back as a GitHub review. Spec: `docs/specs/github-pr-review.md`. Design: https://claude.ai/artifact/AjH1PsCK76bjmEJj23BKEo.

## Terms

- **Pull request** — a PR on the project's `origin` (`GitHubRemote`), read through the user's `gh` login. Never cached beyond the session.
- **Review** (`ReviewRecord`) — one review of one PR head: the sibling worktree at `refs/pull/<n>/head`, the reviewer terminal, the draft (verdict + summary), its findings. A new head gets a new review.
- **Reviewer** — a `TerminalSession` (kind `.claude`, engine Claude Code or Grok Build) booted in the review's worktree with the `orc-pr-reviewer` agent by default, after the project's Node dependencies are installed there, so it can build, test and run the PR. It is a normal Team terminal; nothing here calls a model API.
- **Finding** — one thing to say about the PR: severity, title, anchor (`path:line` in the head), the inline comment text, evidence. Filed by the reviewer (`pr_add_finding`, first pass or discussion) or by the operator. `included` = goes into the review.
- **Draft** — what will be posted: the effective verdict, the included findings' `postedBody` and the summary comment.
- **Reproduction tests** — the reviewer's proof tests, committed on the review branch on top of the PR head (one per finding, test files only, `ReviewerCommit`). They are not part of the review (every diff is base → `headSHA`). Posting pushes them to the PR's branch first (`ReviewTestPush`: never forced; refused when the branch moved, a fork disallows maintainer edits, or a commit touches non-test files) and the review body links them; when they can't be pushed the body carries them as a `git am` patch.
- **Summary comment** — the review body above the comments: what the author is asked to change, never what the PR does. Written when the review is posted (`ReviewSummaryWriter`, `claude -p` over the verdict and the included findings, a plain list when that fails) into `ReviewRecord.summary`, unless the operator wrote their own (`editedSummary`), which is posted as is. The reviewer does not write it.
- **Post** — one `gh api` review creation (`ReviewPostPayload`). Findings GitHub cannot anchor (no path/line, or a path the PR did not change) go into the review body under "Outside the diff".
- **Report** (`PullRequestReport`) — the reviewer's one `result` channel message ending its first pass: `VERDICT: approve|comment|request_changes`, then at most a short note to the operator (never posted). Sets `suggestedVerdict`; findings filed after it are `.discussion`.
- **Reviewer address** (`PullRequestAddress`) — the project's virtual inbox `pr-review:<8hex>` the report is sent to; registered on the `ControlServer` (`registerVirtualInbox`).
- **Brief** (`PullRequestBrief`) — the per-PR facts and the contract above, typed as the reviewer's first prompt (and again by "Re-run first pass"). It asks the reviewer to load the **review skill** and carries only what the app depends on (tools, report address, `VERDICT:` line, the worktree rules: run and edit, never commit, push or write to GitHub).
- **Review instructions** — how a review is done: the method, the severities, the verdict, the rules. One shared text for every project plus an optional extra per project, plain files under `<App Support>/pr-review/` (`ReviewInstructions`), edited in Settings → Pull Requests. The reviewer gets them joined from the `pr_review_instructions` MCP tool, read fresh on every call, so a change needs no release and no restart. Every settled version is backed up in `pr-review/backups/`. The `orc-pr-reviewer` agent's body and the brief only say to call the tool; the app's contract (report shape, never push) stays in the brief.
- **First pass** — from the brief to the report. `ReviewRecord.firstPassStartedAt` is when the current brief was typed (`startReview`, start-again, "Re-run first pass", or a resume that re-armed it); `firstPassFinishedAt` is set when the report is read and cleared by "Re-run first pass". The UI counts the pass between the two.
- **Base** — the commit the PR's changes are diffed against, pinned on the review at checkout (`ReviewRecord.baseSHA` = merge-base of GitHub's `baseRefOid` and the head, fetched by SHA; `origin/<base>` as the fallback). `changedPaths`, `diff`, the brief's `git diff <baseSHA>...HEAD` and `pr_context.base_sha` all use it, so a base branch that moves on, merges the PR or is deleted never changes or empties the diff. A review from before schema v3 has none and diffs against the live merge-base.
- **Login** — the user's `gh` account on the project's GitHub host (`gh api user`, once per host per app run), published per project as `PullRequestStore.logins` / `gitHubLogin(project:)`. It marks `PullRequestSummary.reviewRequested` (the user is in the PR's `reviewRequests`; teams are not expanded) and lets the UI tell the user's own PRs apart.

## Rules

- **A review is one PR head.** `startReview` on a PR whose head moved discards the live or detached review and creates a new record.
- **Start again** (same PR, same head, status `.detached`): the record is reused — `startPlan` picks it, `prepareForStartAgain` keeps findings, summary and verdicts, resets session id, first-pass clock and status, applies the newly picked engine / model / effort; the worktree is checked out again only when its folder is gone; a new reviewer is spawned. A `.posted` or `.discarded` review is history and never reused.
- **A discarded review drops its findings.** `discardReview` deletes the findings rows with the draft (the record stays as history and is never reused); a `.posted` review keeps them as the record of what went out.
- **Posting cleans up.** `postReview` runs `discardReview` right after GitHub accepts the review: the reviewer terminal closes, the worktree, branch and `refs/pr/N` go, the record stays `.posted` with its findings. A posted review's diffs read from the project's repo (shared object store; the head fetched by SHA if pruned).
- **A paused reviewer resumes in place.** After an app relaunch the reviewer session rehydrates paused; `resumeReviewer`, `rerunFirstPass` and `typeIntoReviewer` resume it through `TerminalStore.resumeIfPaused` without touching the Projects selection, and the brief / text is typed once the agent is ready. A resumed reviewer is a fresh agent, so `resumeReviewer` re-arms a first pass that never reported (`needsFirstPass`: no `firstPassFinishedAt`, status `.starting` / `.active`): the brief is typed again, the clock restarts and the report is awaited.

## Relationships

- Uses Orchestrator core for `TerminalStore` (spawn / find / close the reviewer), `Worktrees` (git), `ProjectInitializer` (seed the worktree), `AgentEngine`.
- Plugs into `ControlServer` through `PullRequestCommandHandlers` (factory injection in `OrchestratorApp`); MCP tools in `orc mcp` relay to those commands.

## Storage

`<App Support>/pull-requests.sqlite` (ADR-0008, `PullRequestDatabase`, schema v4; v1 → v2 adds `reviews.first_pass_finished_at`, v2 → v3 `reviews.base_sha`, v3 → v4 `reviews.first_pass_started_at` (= `created_at` for existing rows), each applied after a `pre-migrate` backup): `reviews`, `findings` (cascade on review delete). One row set per `RootProject.id`. The worktree is `<project>-worktrees/pr-<n>` on branch `pr/<n>-<sha7>`, the head fetched as `refs/pr/<n>` in the main checkout (`PullRequestGit`).

## Wiring the app must do

`configure(terminals:broker:)` in `onAppear` (the broker is how the report is read) and `attachControlPlane(server)` once the `ControlServer` is up (registers the reviewer inbox per project). `PullRequestControlHandlers.make(store:)` on `server.pullRequestHandlers`.
