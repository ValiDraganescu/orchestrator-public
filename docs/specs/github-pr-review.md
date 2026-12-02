# GitHub PR review tool — baseline

**Status: built (2026-10-16) on branch `worktree/pr-reviews`; context doc at `Sources/OrchestratorPullRequests/CONTEXT.md`, doctor at `Sources/OrchestratorCore/Doctor/CLAUDE.md`.** §5 ends with the decisions; the rest records what the
codebase, the machine and the user's repositories look like before the design starts, so
every design session orients from the same facts. The spec replaces this section once the
design is settled (same shape as `project-treemap.md`).

## 1. What the app has today

> Note (2026-10-16, round 2): this worktree branches from `7ed7b82`; `main` is ahead
> (`5232a91`) and already has `AgentEngine` (Claude Code / Grok Build terminals,
> `Sources/OrchestratorCore/AgentEngine.swift`, `GrokAgents/`), a toolbar project picker
> with worktree tabs, and a Files mode. The inventory below predates those; rebase this
> branch on `main` before cutting tasks.

**No GitHub or pull-request code exists.** Zero `gh` invocations, zero GitHub API calls,
no PR type anywhere in `Sources/`. The only `.github` reference is
`FactoryRules.classify`, which treats `.github/` as a sensitive path.

**Constraint (operator, 2026-10-16): the PR tool has nothing to do with the Factory.**
The Factory tab is slated for removal in a future version, so the PR tool must not
depend on `FactoryLine`, `factory.sqlite`, the stage agents or their report contract.
The Factory is described below only as prior art for "an agent reviews a diff and
reports in a parseable shape"; none of it is a dependency.

**"Review" today means the Factory review stage**, which works on a local commit range,
not a PR:

- `FactoryRules.reviewBrief` (`Sources/OrchestratorCore/Factory/FactoryRules.swift:241`)
  briefs a disposable `--agent orc-factory-reviewer` terminal with the task, the
  operator's and builder's Gherkin acceptance, the catalogue features the diff touched,
  the check verdicts, the build agent's report and `base..head`.
- The agent is read-only, answers three questions (implemented as asked? what else did
  it touch? does it hold up?), walks every scenario, and sends ONE `result` channel
  message: `STATUS: APPROVE|REJECT` plus one `SCENARIO: <title> — PASS|FAIL <evidence>`
  line per scenario. `FactoryAgentReport.parse` / `FactoryScenarioReport.parse` read it;
  any FAIL is a reject; a reject becomes the next build attempt's brief verbatim.
- Verdicts land on `FactoryCycle` in `factory.sqlite` and drive the merge gate
  (`human` / `auto` per change class).

**Agent-side review that already exists in every session** (Claude Code, not the app):
the built-in `/code-review` skill (levels low…max, `ultra` cloud review, `--comment`
posts inline PR comments, `--fix` applies findings) and the mattpocock `code-review`
skill (Standards axis + Spec axis in parallel sub-agents). Neither is wired to the app.

**Precedents a PR tool would reuse:**

| Concern | Precedent |
|---|---|
| Secrets | `Secrets` keychain enum (`OrchestratorCore/Secrets.swift`): ElevenLabs key, X OAuth tokens + client id, Coolify URL + token |
| Settings UI | Settings → Integrations: `CoolifyIntegrationSection`, `XIntegrationSection`, `BrowserExtensionSettings` |
| Env into agent shells | `Shell.defaultEnvironment` injects `COOLIFY_BASE_URL` / `COOLIFY_TOKEN` (and `ORCHESTRATOR_*`) only into Orchestrator-spawned shells |
| External HTTP API client | `XAPIClientProtocol` + `XAPIClient` + `OfflineXAPIClient` + `XAPIClientFactory`, OAuth via `XOAuthClient` / `XOAuthTokenManager` (Knowledge base target) |
| Bounded context | Own SwiftPM target with `CONTEXT.md` + `docs/adr/`; handlers injected into `ControlServer` from `OrchestratorApp` (`passwordHandlers`, `knowledgeHandlers`) |
| App-global storage | One SQLite per context under App Support (`factory.sqlite`, `knowledge.sqlite`); ADR-0008 forbids git-tracked state files |
| Git plumbing | `Worktrees` (`OrchestratorCore/Worktrees.swift`): `create`, `mergeAndCleanup`, `removeWithoutMerge`, `hasRemoteBranch`, `defaultBranch`, `localBranches`, `currentBranch`, `checkout`, `isWorkingTreeDirty`, `runGit`. No fetch-a-PR-head helper. |
| Spawning an agent on a checkout | `TerminalStore.addWorktreeClaudeChild` / `addClaudeChild(ofRoot:)` with `agent` / `model` / `effort`; `ClaudeTerminal.launchCommand` |
| Agent → app reporting | Channel `result` message to a virtual inbox (`factory:<8hex>`, `FactoryAddress`); `FactoryAgentReport.parse` |
| Markdown rendering in a pane | `Views/Projects/Library/MarkdownWebView.swift` via `LibraryDetailRouter` |
| Browser side | Extension is password-manager-only (`nativeMessaging`, `activeTab`, `storage`); host `com.orchestrator.assistant` answers only `password_*` events |

**UI surface:** five bottom tabs (`AppTab`: projects ⌘1, factory ⌘2, servers ⌘3,
passwords ⌘4, assistant ⌘5). Projects tab = sidebar tree + `TerminalDetail` with a
Library detail router, file tree + viewer overlay, treemap toggle, and a branch bar with
a Project Settings popover (default-branch picker only). Factory tab = header, release
strip, metrics strip, line board, right rail.

**Control plane:** 60 control-socket commands and 37 MCP tools today (terminals,
channel, factory queue + catalogue, reminders, knowledge, runs, video, localhost
subdomains, speak, create_worktree, adopt_external_session). Adding a tool means a
`ControlServer.dispatch` case plus a `Tool(...)` entry in `Sources/orc/MCP.swift`.

## 2. The machine

| Item | Value |
|---|---|
| `gh` | 2.88.1 at `~/bin/gh`, logged in as `ValiDraganescu` (keyring), git protocol ssh |
| Token scopes | `repo`, `read:org`, `gist`, `admin:public_key` |
| git | 2.50.1 (Apple) |
| GitHub plan | acme-corp is on Free (branch-protection API answers 403); others unverified |

`gh` lives in the user's own `~/bin`, not a system path, so a subprocess from the app
must resolve it the way `Worktrees.resolveGitURL` resolves git (probe, then `which`).

## 3. Where pull requests actually happen

Orchestrator projects (`state.json` roots) and their remotes:

| Project | Remote |
|---|---|
| orchestrator | ValiDraganescu/orchestrator (private) |
| bookings_api | acme-corp/bookings-api (private) |
| migration | acme-corp/migration |
| harborv2 | harbor/harbor-v2 |
| fleet-driver, fleet-tracker | fleet-co/* |
| shopfront, teaching-games | ValiDraganescu/* |
| assistant, northwind, inkwell | no remote |

**This repo has never had a pull request.** Its flow is Factory worktrees → `dev`
(integration branch) → Release → `main`; merges are local `--no-ff`.

**The PR workload is `acme-corp/bookings-api`:** 198 PRs to date, 3
open right now (two by `octocat`, one by the user), 8 collaborators, PRs authored almost
entirely by the user and `octocat`. It has a PR template (Summary / Motivation and
Context / Changes / How to Test / Risk / Additional Notes + screenshots), CI on
`pull_request` (jobs `tested`, `test`, `static`, `fd`), and release / deploy-staging /
deploy-prod workflows. **The last 25 merged PRs carry zero reviews and zero review
comments** (verified through the REST API, not just `gh pr list`). Review, if it
happens, happens outside GitHub.

## 4. How design is done in this repo

The Project treemap set the convention (Factory tasks T1–T6, 2026-09-13): a
`wayfinder:map` task kept out of the line, child decision tickets tagged
`wayfinder:grilling` / `wayfinder:research` / `wayfinder:prototype`, each closed with a
RESOLUTION note, the settled spec written to `docs/specs/<feature>.md`, glossary terms
added to `CONTEXT.md`, then `orc-factory-planner` cuts build tasks with Gherkin
acceptance. The map's tickets are cancelled once resolved (no code change of their own).

Skills available in this session for that flow: `grilling`, `research`, `prototype`,
`domain-modeling`, `codebase-design`, `orc-macos-architect`. The plugin's `wayfinder`
skill itself is not loaded in this session (it exists in the installed plugin at
`skills/engineering/wayfinder/`). There is no `/design` skill.

## 5. Fog — questions the design has to answer

Listed, not answered.

- **Which review?** Reviewing other people's PRs assigned to the user, reviewing the
  user's own PR before/after opening it, or both. The workload says: a two-person team
  with no GitHub reviews today.
- **Which repos?** Only Orchestrator projects with a GitHub remote, or any repo `gh`
  can see (acme-corp, fleet-co, harbor orgs).
- **Where it lives.** A sixth tab, a Projects-tab pane next to Runs / Treemap, a
  Factory station, or an agent-only MCP tool with no UI.
- **Who reviews.** A disposable stage agent (Factory pattern: brief → one `result`
  message with a parseable contract) versus the operator's interactive session running
  `/code-review`.
- **Where the review goes.** Back to GitHub as a real review (approve / request
  changes / inline comments via `gh api`), or stays local in a pane / SQLite record;
  whether posting is ever automatic.
- **Checkout model.** Fetch `refs/pull/N/head` into a throwaway worktree (sibling-folder
  layout the app already uses) versus reviewing from the API diff only.
- **Auth.** Reuse the `gh` login (subprocess, zero setup, user-scoped PAT) versus an
  app-owned token in `Secrets` with a Settings → Integrations section (precedent:
  Coolify, X).
- **The reviewer's knowledge.** Whether it reads the PR template's Risk section, the
  repo's CI results, linked issues, and the target repo's own `.claude/` standards.
- **Inputs beyond the diff.** CI status, the PR body (template sections), linked
  issues, the `.claude/` standards of the target repo.

### Settled by the operator (2026-10-16, design round 2)

Canvas: https://claude.ai/artifact/AjH1PsCK76bjmEJj23BKEo

- **Per project, no project list.** The Pull Requests tab shows one project at a time,
  chosen with a header project picker (same shape as the Factory header). There is no
  sidebar of repositories. A project without a GitHub remote shows an empty state.
- **The reviewer is an ordinary agent terminal.** A `TerminalSession` (kind `.claude`,
  engine `AgentEngine` = Claude Code or Grok Build, picked at start with agent / model /
  effort like a new Team terminal) in a sibling worktree at the PR head, alive for the
  whole review, listed under the project's Team. No Claude API, no Agent SDK. The
  finding tools must reach both engines through `orc mcp`; verify Grok Build gets the
  same `.mcp.json` wiring.
- **Whole checkout, not the diff.** Reviewer and operator both see the full repo at the PR head.
- **Findings are a store.** The reviewer writes it through `pr_add_finding` /
  `pr_update_finding`, in the first pass and in the discussion; the operator adds by hand.
- **Every finding shows its diff**, with the draft inline comment under its anchor.
- **Ask about a selection.** Selected lines offer "Ask the reviewer" (types
  `path:from-to` + the lines at the prompt) and "New finding here".
- **Every string that reaches GitHub is editable**: verdict (reviewer only suggests),
  summary, each inline comment, with restore. Unticked findings stay local; findings
  outside the diff post as general comments.
- **"Send to my terminal" is dropped.**

New fog opened by these decisions:

- How to type a selection into the PTY so Claude Code and Grok Build both take it as
  one pasted block, and whether a trailing newline is ever sent.
- Whether the first pass is a brief delivered on boot (like `send_agent_message`) or
  the agent's own system prompt plus a `pr_context` tool it calls for PR body, checks
  and the diff list.
- Where the findings and drafts live: `pr-reviews.sqlite` per ADR-0008, keyed by
  project + PR number + head SHA; what happens to anchors when a new push moves lines.
- The post-back call shape: one `gh api repos/{o}/{r}/pulls/{n}/reviews` request with
  `comments[]` (path, line, side, body) and `event`, plus separate issue comments for
  out-of-diff findings.

## 6. Sibling need: a "doctor" (operator, 2026-10-16)

The app leans on many external things, and nothing today reports their state in one
place. The operator wants a **doctor**: an MCP tool an agent calls when the user asks,
answering "what is installed, what is logged in, what is missing, how to fix it". The
PR tool is the first consumer (`gh` present? logged in? which account? which scopes?),
but the inventory is app-wide. What the code depends on today, from a grep of
`Sources/` (most subprocesses run through the login shell with `-lc`, so PATH matters):

| Dependency | Used by | Today's check |
|---|---|---|
| `git` (probed at 5 well-known paths, then `which`) | Worktrees, treemap universe, release flow | `Worktrees.resolveGitURL` only |
| `claude` CLI | every agent terminal | none; a failed boot shows in the PTY |
| `gh` | nothing yet (PR tool will) | none |
| `pnpm` / `yarn` / `bun` / `npm`, node | worktree auto-install, video kit, app-store-screenshots skill | lockfile detection only |
| `jq` | Bash denylist hook (`block-dangerous-bash.sh`) | hook fails open when missing |
| `launchctl` | release script jobs | assumed |
| Caddy or nginx, `~/.local/dev-certs/` | localhost subdomains | `list_localhost_subdomains` reads the files |
| `~/git/dev/mlx-audio` venv + Kokoro | Narrator fallback, `orc-use-audio` skill | `Narrator.embeddedUsable` flag, once per run |
| FluidAudio model weights (`~/Library/Application Support/FluidAudio/Models/`) | STT (Parakeet EOU + TDT), TTS (Kokoro ANE) | download progress in the voice HUD only |
| Apple Intelligence (FoundationModels, macOS 26) | optional dictation cleanup | opt-in toggle, no probe |
| IntelliJ IDEA (REST 63342…63361, Toolbox launcher) | treemap file open | probed per click |
| Keychain secrets: ElevenLabs, X OAuth, Coolify, OpenRouter (`.env`) | skills + integrations | each Settings section shows its own state |
| Bridge server + APNs, paired iPhone | reminders / alarms, passwords | Settings → Bridge status row |
| Chrome / Firefox extension + native host manifest | passwords, knowledge capture | Settings → Extension |
| Accessibility trust | Option+Space paste into other apps | prompted on first use |
| Microphone TCC | dictation | prompted on first use |
| Code-signing identity (Apple Development cert) | `make install` | Makefile only |

Open for the design of the doctor: whether it is one MCP tool (`doctor`) returning a
structured report that the agent relays, or also a Settings pane; which checks are
cheap enough to run on every call versus cached; whether each integration registers its
own check (same seam pattern as `passwordHandlers` / `knowledgeHandlers`) so a new
dependency cannot be added without a doctor line.
