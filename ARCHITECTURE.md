# Orchestrator — Architecture & Roadmap

## The One Idea

**Orchestrator is a shell for Claude Code agents that lets them work as a team.** It provides four primitives and nothing else:

1. **Terminals** — named, persistent places where Claude instances run, arranged in a tree. Each terminal belongs to exactly one `RootProject`, assigned at spawn and immutable thereafter.
2. **A channel** — a typed message bus (Claude Code Channels protocol) so agents can send each other tasks, questions, results, and status. Records are kept in a per-session ring buffer and pushed to subscribers; no polling.
3. **Project artifacts** — PRDs are app-private (under `~/Library/Application Support/Orchestrator/prds/<encoded-cwd>/`) so they never land in the user's git repo. Repo-visible surfaces — subagents (`<projectRoot>/.claude/agents/*.md`), slash commands (`<projectRoot>/.claude/commands/*.md`), and the prompt extension (`<projectRoot>/.claude/prompt-extension.md`) — are standard Claude Code primitives that survive the user opening their repo without Orchestrator.
4. **Worktrees** — first-class `git worktree`-rooted Claude terminals. Spawn a Claude in a sibling-folder checkout on a fresh `worktree/<slug>-<short>` branch, let it work, then merge back into the fork branch (or delete without merging). Optional Node.js install runs before Claude boots; optional remote-branch deletion runs after the merge.

The app is **not** a product manager, not a build tool, not a CI system. Its entire job is to stand up the primitives and get out of the way.

**Adjacent capabilities** — these aren't "the one idea," but they earn their keep by living in the same window:

- **Password vault.** A local-first, zero-knowledge password manager (Argon2id KDF + AES-CBC, schema cloned from the SecondMe app), browsable from a second top-level tab in the same window. The vault file is under app-support, the master password never leaves the Mac, and a `+` browser extension fills credentials via a native-messaging host that talks to the same `ControlServer` that drives the agent UI.
- **Phone link.** The iOS app (`OrchestratoriOS/`) syncs the vault and reminder alarms straight with the Mac over the local network — TLS with a pre-shared key from a pairing QR, Bonjour discovery, no server (`Sources/OrchestratorCore/PhoneLink/CLAUDE.md`, ADR 0012). The Mac holds a zero-knowledge hub store (every sensitive field `*_encrypted`) that both its own vault and the phone sync against.

Both adjacent capabilities reuse the agent-side foundations (`ControlServer`, the AF_UNIX protocol, the per-app data dir, `ProjectInitializer` as a template for idempotent first-run setup) instead of re-inventing them. The two top-level tabs in the window — **Projects** (agents) and **Passwords** (vault) — are the only place that adjacency is visible to the user.

**Why workers are standalone Claude Code instances, not subagents:** a subagent (invoked via Claude Code's `Agent` tool) cannot spawn further subagents — its toolbox is narrower than a top-level session's. Our workers need to delegate further (a review worker spawning a helper to check one file; a backend worker spawning a test-runner). That forces workers to be real Claude processes in their own terminals, reachable via the channel. The `.claude/agents/*.md` files serve as **authoring source** — the PM reads them when composing a task message, and any Claude in the repo can invoke them ad-hoc via `/agents`. Runtime is always a terminal + channel.

## Roles (what the agents do, not what the app does)

| Role                                                 | How it's spawned                                                         | What it does                                                                                                                    |
|------------------------------------------------------|--------------------------------------------------------------------------|---------------------------------------------------------------------------------------------------------------------------------|
| **User**                                             | —                                                                        | Creates root projects, chats with agents, writes PRDs interactively.                                                            |
| **PRD agent**                                        | User invokes `/orc-prd` in any terminal.                                 | Interviews the user, writes a PRD via `create_prd` MCP tool.                                                                    |
| **PM agent**                                         | User invokes `/orc-pm <prd>` in a root's Claude terminal.                | Reads the PRD, spawns worker agents, dispatches tasks via `send_agent_message`, monitors the channel, drives to completion. |
| **Worker agents (backend / frontend / review / qa)** | Spawned by the PM agent via `new_claude_terminal` with `parent_is_self`. | Do focused work; report back via the channel. The role is just a title + a template — the agent is a generic Claude.            |

Workers can spawn sub-workers the same way. The tree is the org chart.

## Architecture

### System context

```mermaid
flowchart LR
    User[User]
    App[Orchestrator app<br/>SwiftUI + AppKit]
    MCP[orc mcp<br/>MCP stdio server]
    Claude[Claude Code CLI<br/>inside a PTY]
    FS[(App support<br/>~/Library/Application Support/Orchestrator)]
    Repo[(User's git repo<br/>.claude/agents .claude/commands .mcp.json)]

    User -->|clicks, types, chats| App
    App -->|forkpty + login shell| Claude
    Claude -->|JSON-RPC over stdio| MCP
    MCP -->|AF_UNIX JSON-lines<br/>control.sock| App
    App -->|reads/writes private state| FS
    App -->|writes seeded subagents,<br/>slash commands, .mcp.json| Repo
    Claude -->|reads| Repo
    App -.Channels notifications.-> Claude

    classDef boundary fill:#f5f5f5,stroke:#888,stroke-dasharray:4 4
    class FS boundary
    class Repo boundary
```

Every Claude runs inside a PTY owned by the app. Every tool call travels over a stdio pipe to its co-located `orc mcp` subprocess, then over a **single shared** AF_UNIX socket (`control.sock`) to the main app process, which is the single source of truth. Project scoping is by **cwd-prefix matching** — `PRDStore.effectiveProjectPath(forCwd:)` and `SlashCommandsStore` resolve "which project does this belong to" by longest-prefix match on the calling session's cwd, so a worker spawned in a subdirectory still finds its project's PRDs.

### Process topology

```mermaid
flowchart TB
    subgraph Host[macOS host]
        App[Orchestrator app process<br/>ControlServer: single Listener]
        Sock[(control.sock<br/>AF_UNIX)]
        subgraph ProjA[Project A — root cwd /repo-a]
            subgraph T1[Terminal: PM agent<br/>PTY owned by app]
                Shell1[login shell]
                ClaudePM[claude<br/>--dangerously-load-development-channels server:orchestrator]
                MCP1[orc mcp subprocess<br/>ORCHESTRATOR_SOCKET=control.sock<br/>ORCHESTRATOR_SESSION_ID=&lt;uuid&gt;]
                Shell1 --> ClaudePM
                ClaudePM -->|stdio| MCP1
            end
            subgraph T2[Terminal: backend worker<br/>PTY owned by app]
                Shell2[login shell]
                ClaudeBE[claude --resume &lt;id&gt; ...]
                MCP2[orc mcp subprocess]
                Shell2 --> ClaudeBE
                ClaudeBE -->|stdio| MCP2
            end
            MCP1 ---|JSON-lines| Sock
            MCP2 ---|JSON-lines| Sock
        end
        subgraph ProjB[Project B — root cwd /repo-b]
            subgraph T3[Terminal: worktree Claude<br/>PTY owned by app, cwd=/repo-b-worktrees/wt-...]
                Shell3[login shell]
                ClaudeFE[claude --resume &lt;id&gt; ...]
                MCP3[orc mcp subprocess]
                Shell3 --> ClaudeFE
                ClaudeFE -->|stdio| MCP3
            end
            MCP3 ---|JSON-lines| Sock
        end
        App --- Sock
    end
```

Key points:
- **One shared control socket** at `~/Library/Application Support/Orchestrator/control.sock`. `ControlServer` runs a single `DispatchIO`-backed Listener — every `orc mcp` subprocess, every `orc` CLI invocation, and every internal probe connect there.
- Each `orc mcp` subprocess identifies its session via `ORCHESTRATOR_SESSION_ID` injected into the PTY env at spawn. The app uses that to decide which session a command came from (`whoami`, addressing, default cwd for `create_prd` / `send_agent_message`, …).
- Project scoping is **by cwd**, not by socket. `PRDStore.effectiveProjectPath(forCwd:)` and the corresponding `SlashCommandsStore` methods do longest-prefix match against open roots. A worker in Project A's worktree at `/repo-a-worktrees/wt-foo/src` resolves to Project A and only sees Project A's PRDs.
- The app is the only actor that holds mutable state (terminal tree, subscriptions, channel ring buffers, filesystem I/O). The `Broker` keys per-session ring buffers (cap 50) by `sessionID`. Subscriptions live in `ControlServer` as `[UUID: Set<ObjectIdentifier>]`.
- **Sticky session identity**: a session's UUID is set at spawn and persisted; the captured Claude session id (from the SessionStart hook) is also persisted and used for `--resume` after rehydration. `cd`'ing inside the PTY changes the tracked cwd but not the session's identity.

### Message flow: PM dispatches a task to a worker

```mermaid
sequenceDiagram
    autonumber
    participant PM as PM agent<br/>(Claude)
    participant PMCP as orc mcp (PM)
    participant App as Orchestrator app
    participant WMCP as orc mcp (worker)
    participant W as Worker agent<br/>(Claude)

    PM->>PMCP: tools/call send_agent_message<br/>{to: "backend", agent: "backend", placeholders: {...}}
    PMCP->>App: send_agent_message (control socket)
    App->>App: load subagent body from <project>/.claude/agents/backend.md
    App->>App: strip frontmatter, substitute {{MANAGER_ADDRESS}}, {{ROLE}}, caller values
    App->>App: reject if any {{...}} remain
    App->>App: record ChannelMessage in Broker
    App->>WMCP: channel_message event (push)
    WMCP->>W: notifications/claude/channel<br/>(surfaces as a user message in worker's convo)
    App-->>PMCP: {message_id, recipients, ...}
    PMCP-->>PM: success

    Note over W: Worker does the work<br/>(editor, build, tests)

    W->>WMCP: tools/call send_message<br/>{to: "<pm-addr>", type: "result", reply_to: <id>, content: "done"}
    WMCP->>App: send_message
    App->>PMCP: channel_message event (push)
    PMCP->>PM: notifications/claude/channel
```

No polling. The app pushes; Claude Code's MCP client surfaces the push as an incoming message.

### Storage model

Project-scoped state is split deliberately between two locations: **Orchestrator-private surfaces** that should never land in the user's git repo (PRDs, templates, app state) live under `~/Library/Application Support/Orchestrator/`. **Repo-visible Claude Code surfaces** that the user expects to commit and share live under `<projectRoot>/.claude/`. Same project, different intent.

```mermaid
flowchart LR
    subgraph AppSupport[~/Library/Application Support/Orchestrator]
        State[state.json<br/>schemaVersion=5<br/>open roots, sessions, worktree fields<br/>NO scrollback, NO content]
        Backups[state.json.backup-&lt;ISO8601&gt;-&lt;reason&gt;.json<br/>created on migration / failed-load]
        Logs[logs/orc-mcp.log]
        Sock[control.sock — single shared AF_UNIX listener]
        PRDs[prds/&lt;encoded-cwd&gt;/<br/>prd-foo.md / fix-bar.md / done/...]
        Vault[vault/orchestrator.vault<br/>SQLite + 512-byte JSON header<br/>Argon2id KDF + AES-CBC]
        Hub[phone-link.sqlite<br/>hub store: encrypted entries + salt + rev]
    end

    subgraph BrowserDirs[~/Library/Application Support/&lt;browser&gt;/NativeMessagingHosts]
        ExtManifest[com.orchestrator.host.json<br/>path → bundled orc binary]
    end

    subgraph Repo[User's git repo at /path/to/project — COMMITTED unless noted]
        Code[source code]
        MCP[.mcp.json — orchestrator entry pointing at orc binary]
        subgraph ClaudeDir[.claude/]
            A1[agents/backend.md, frontend.md, review.md, qa.md ...]
            C1[commands/orc-prd.md, orc-pm.md, orc-commit.md, ...]
            PE[prompt-extension.md — appended via --append-system-prompt]
            SL[settings.local.json — SessionStart hook, GITIGNORED]
        end
    end

    AppSupport -.references by cwd.-> Repo
```

**The rules:**

- **PRDs are app-private, not committed.** Storage: `~/Library/Application Support/Orchestrator/prds/<encoded-cwd>/` where `<encoded-cwd>` is the cwd with `/` → `|` (reversible, human-readable). Active PRDs live as `prd-<slug>.md` / `fix-<slug>.md`; archived ones move to a `done/` subdir. Filesystem is the source of truth — no manifest. **`PRDStore.effectiveProjectPath(forCwd:)` does longest-prefix match**, so a worker in `/repo/src` finds the PRDs at `/repo`. New PRDs created from a sub-path save at the deepest existing match (or the cwd when none).
- **Subagents are repo-committed AND double as message templates.** `<projectRoot>/.claude/agents/*.md` are real Claude Code subagent definitions (valid YAML frontmatter: `name`, `description`, `tools`, `model`). They're discoverable via `/agents` in any Claude session in this repo, inside or outside Orchestrator. They're also the **template source for `send_agent_message`** — the PM names a recipient and a set of placeholders, the app loads `<recipient>.md`, strips the frontmatter, substitutes `{{UPPER_SNAKE}}` tokens (auto-injecting `{{MANAGER_ADDRESS}}` and `{{ROLE}}`), and delivers the rendered body as a `task` channel message. Unresolved placeholders reject the send.
- **Slash commands are repo-committed.** `<projectRoot>/.claude/commands/*.md` are standard Claude Code project commands — each file becomes `/<basename>` in Claude Code, with `description` / `argument-hint` / `allowed-tools` / `model` frontmatter and a body that supports `$ARGUMENTS` / `$1` / `$2`. **Hot-reload**: edits are picked up within the same Claude session — no restart needed (contrast: subagents require a restart). `ProjectInitializer` seeds `orc-prd.md`, `orc-pm.md`, and `orc-commit.md` on first init; user edits survive reopens, and a per-row "Restore Default" pulls in updates to the bundled body.
- **Prompt extension is repo-committed.** `<projectRoot>/.claude/prompt-extension.md` — the body is appended to every Orchestrator-spawned Claude via `--append-system-prompt`. Read at spawn time; missing/empty → flag omitted. Edits affect the next spawn, not the running Claude.
- **`.claude/settings.local.json` is NOT committed.** Standard Claude Code convention. Holds the SessionStart hook that reports captured Claude session IDs back to Orchestrator for resume.
- **`~/Library/Application Support/Orchestrator/state.json`** at `schemaVersion=5` holds the open roots, sessions (UUID, `customTitle`, last-known `cwd`, worktree fields `worktreePath` / `worktreeBranch` / `worktreeForkedFrom`), and selection. **No scrollback, no running processes, no PRD/template/command content.** Schema migrations are versioned (frozen `PersistedSessionV4`, current `PersistedSessionV5`, `migrateV4toV5`); see "Persistence migration discipline" below. Failed migrations write a timestamped backup before surfacing — the **File → Restore from Backup…** menu lets the user pick from recent backups.
- **`control.sock`** — single shared AF_UNIX listener. Created on app launch, unlinked on quit. The 104-byte `sun_path` limit is well within reach.
- **`vault/orchestrator.vault`** — encrypted password database (SQLite + custom 512-byte JSON header, see "Password vault" below). Lives under app-support, never in the user's git repo. The master password is in Keychain only when Touch ID is enabled (one entry, ACL-bound to the app).
- **`phone-link.sqlite`** — the phone link's hub store (encrypted entries, salt, rev). Paired devices and their secrets are in the Keychain (`PhoneLinkDevices`).
- **Browser-extension native messaging manifests** at `~/Library/Application Support/<browser>/NativeMessagingHosts/com.orchestrator.host.json`. `BrowserExtensionInstaller.updateManifestIfNeeded()` runs on every launch to keep the manifest's `path` field pointed at the bundled `orc` binary (it would otherwise drift out of sync with `make app` rebuilds).

### App tabs (Projects / Passwords)

The window is a two-tab layout. The bottom of the window holds an `AppTabsBar` with one button per `AppTab`; the top of the window is a standard macOS titlebar/toolbar that the active tab fills with its own toolbar items.

```
┌──────────────────────────────────────────────────────────┐
│ ●●● Orchestrator              [+ tab-specific toolbar ▶] │  system titlebar
├──────────────────────────────────────────────────────────┤
│             │                                            │
│  Sidebar    │   Detail                                   │
│  (active    │   (active tab's NavigationSplitView        │
│   tab's)    │    detail column)                          │
│             │                                            │
├─────────────┴────────────────────────────────────────────┤
│   📁 Projects     🔒 Passwords                           │  AppTabsBar (40pt)
└──────────────────────────────────────────────────────────┘
```

- `AppTab` is `enum { projects, passwords }`. The selected tab is `TerminalStore.currentTab` (persisted via `Codable`). Cmd+1 / Cmd+2 are reserved for switching (wired by future PRs; the enum already declares each tab's `keyboardShortcut`).
- `ContentView.tabContent` is a **ZStack of two `NavigationSplitView`s**, one per tab. Both stay mounted; opacity + `allowsHitTesting` decide which one is interactive. We chose ZStack over a `switch` because tearing down the inactive subtree would blow away every `@State` inside it — `RootRow.terminalsExpanded`, `TeamSection.expanded`, the PRDs/Subagents/SlashCommands disclosure flags, the `PasswordSidebarView`'s search text, and worst, `TerminalDetail`'s AppKit `HostingView` parent (which would force every PTY view to rebuild). The user lands back on the same tab with the same tree expansion every time.
- **Both NavigationSplitViews ship a `.toolbar { ... }` modifier**, even when the inactive one's body is invisible. This is load-bearing — see "Toolbar items must be tab-gated" below.

### Password vault

A local-first password manager that lives under `~/Library/Application Support/Orchestrator/vault/`. The schema is cloned from the SecondMe macOS app so existing SecondMe users can import (see "SecondMe vault import" in "What's built"); going forward, this is Orchestrator's own format.

**Crypto invariants:**
- **KDF**: Argon2id with `iterations=3`, `memory=65536 KiB`, `parallelism=4`. Salt is 16 bytes, generated once on vault create and stored in the file header. The master password never touches disk.
- **Cipher**: AES-256-CBC with a per-record IV. Wire format is `base64(iv || ciphertext)` so a leaked DB row doesn't leak the IV/ciphertext separation.
- **Header**: a 512-byte JSON header at offset 0 of `orchestrator.vault` records `version`, `salt` (base64), `iterations`, `memory_kib`, `parallelism`, and (v2+) a `verificationToken` — a known plaintext encrypted under the derived key, used to validate the master password without decrypting an entry.

**Schema (v1):**

```
groups            id (PK, TEXT) | title | parent_id (FK groups.id) | icon | created_at | modified_at | deleted_at
entries           id (PK, TEXT) | group_id (FK groups.id, NOT NULL) | title_encrypted | username_encrypted | password_encrypted | url_encrypted | notes_encrypted | totp_secret_encrypted | created_at | modified_at | deleted_at
custom_fields     id (PK, TEXT) | entry_id (FK entries.id) | label_encrypted | value_encrypted | is_secret
attachments       id (PK, TEXT) | entry_id (FK entries.id) | filename_encrypted | content_encrypted | created_at
```

Every column suffixed `_encrypted` carries a base64(iv || ciphertext) blob. Soft delete via `deleted_at` (full hard-delete is by the user via "Empty Trash" — UI not yet built; phone sync carries it as a tombstone).

**The empty-string root-group sentinel.** `entries.group_id` is `NOT NULL` with an FK to `groups.id`. An entry that doesn't belong to any group is stored with `group_id = ""` — and that requires a row in `groups` with `id = ""`. `VaultDatabase.create(...)` calls `seedRootGroup()` immediately after `CREATE TABLE` to insert the sentinel; `INSERT OR IGNORE` makes it idempotent. Without this, every "save entry" without an explicit group fails with `FOREIGN KEY constraint failed`. The reason it's `""` and not `NULL`: historical wire format, and `NULL` would force every list query to use `IS NULL` instead of `=`.

**Touch ID / biometrics.** The macOS Keychain stores the master password under one item (`service: "Orchestrator", account: "vault.master"`) with `kSecAttrAccessControl = .biometryCurrentSet | .privateKeyUsage`. Reading it triggers a `LAContext.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics)` prompt. `PasswordManagerViewModel.unlockWithBiometrics()` reads the password, calls the regular Argon2id path, and wipes the local copy on success. Touch ID is opt-in (the prompt appears the first time the user unlocks with the master password); `requirePasswordNextUnlock` is set after a "Lock Vault" so the next unlock falls back to typed entry.

**`PasswordManagerViewModel` is App-level.** The view model is a `@StateObject` on `OrchestratorApp` (not on `ContentView` or any tab-local view). The reason: the `ControlServer` hands the same instance to the `password_search` / `password_fill` / `password_save` MCP/control-socket handlers, which are reachable from the **native messaging host** (a separate `orc native-host` process spawned by the browser extension). A per-view `@StateObject` would create a second locked vault that the host could never see. Hoist all the way up so the UI binding and the host query are reading the same actor.

### Phone link (Mac ↔ iPhone)

The iPhone syncs the vault and reminder alarms with the Mac directly on the local network; details in `Sources/OrchestratorCore/PhoneLink/CLAUDE.md`, the decision in ADR 0012.

```mermaid
flowchart LR
    Phone[iOS app<br/>LinkClient] ---|TLS-PSK + length-prefixed JSON<br/>Bonjour _orclink._tcp| Hub[Mac: PhoneLinkHub]
    Hub --- Store[(phone-link.sqlite<br/>hub store)]
    MacVault[Mac vault<br/>PasswordManagerViewModel] ---|in-process VaultSyncChannel| Store
    Hub ---|alarm/apply, alarm/state| Reminders[ReminderStore]
```

**One-shot continuations (production incident).** The old bridge client resumed a `CheckedContinuation` from both a pong and a timeout; the second resume trapped the process. Any continuation with more than one possible resume site (timeout + completion, completion + cancel) needs a one-shot wrapper — `LinkReadyLatch` and `LinkPendingRequests` are the current ones. A bare `CheckedContinuation` only works with a single, total resume path.

### Browser extension + native messaging host

A browser extension (Chrome / Firefox / Edge) calls into `orc native-host` over Chrome's NativeMessaging stdio protocol; the host opens a fresh client on `control.sock` and proxies `password_search` / `password_fill` / `password_save` to the live `PasswordManagerViewModel`.

```
[Browser extension] <--JSON over stdio--> [orc native-host] <--AF_UNIX JSON-lines--> [Orchestrator app]
                                                                                          │
                                                                                          ▼
                                                                                 PasswordManagerViewModel
                                                                                  (App-level @StateObject)
```

- **Manifest installation.** `BrowserExtensionInstaller` writes the Native Messaging host manifest to each browser's per-browser path (`~/Library/Application Support/Google/Chrome/NativeMessagingHosts/`, `~/Library/Application Support/Mozilla/NativeMessagingHosts/`, etc.). The manifest's `path` field points at the bundled `orc` binary (resolved via `ORCHESTRATOR_BIN` or `Bundle.main.executablePath`).
- **`updateManifestIfNeeded()` on every launch.** The bundled `orc` path changes every time the user runs `make app` to a new build dir, and `make relaunch` doesn't help if the manifest still points at the old `.build/.../orc`. So `AppDelegate.applicationDidFinishLaunching` calls `BrowserExtensionInstaller.updateManifestIfNeeded()` — idempotent + non-throwing; first-launch no-op when no manifests exist yet.
- **The host process is short-lived.** Chrome spawns it per native-messaging session; the host opens a control-socket client, processes the request, replies, closes. No long-running state.
- **Vault must be unlocked.** A locked vault returns a structured error; the extension surfaces it as a toast asking the user to unlock in the app. We deliberately don't proxy the master password through the host — the user types it in the actual app window.

### Project initialization (first open)

```mermaid
flowchart TD
    Pick[User picks folder via + button or File → New Project…]
    CheckC{.claude/ exists?}
    MkC[Create .claude/]
    CheckA{.claude/agents/&lt;role&gt;.md present? per role}
    WriteA[Seed bundled default subagent .md<br/>for missing roles only]
    CheckCmd{.claude/commands/orc-*.md present? per command}
    WriteCmd[Seed bundled orc-prd.md / orc-pm.md / orc-commit.md<br/>for missing names only]
    CheckMCP{.mcp.json has 'orchestrator' entry?}
    MergeMCP[Merge orchestrator entry pointing at the bundled orc binary —<br/>preserves existing mcpServers]
    Hook[Ensure .claude/settings.local.json SessionStart hook — idempotent]
    Open[Open root in sidebar; first-access seeds<br/>PRD dir + template dir under app support]

    Pick --> CheckC
    CheckC -- no --> MkC --> CheckA
    CheckC -- yes --> CheckA
    CheckA --> WriteA --> CheckCmd
    CheckCmd --> WriteCmd --> CheckMCP
    CheckMCP --> MergeMCP --> Hook --> Open
```

**Init is idempotent and additive.** We never overwrite a user's edits — neither the seeded subagents, nor the seeded slash commands, nor any sibling key in `.mcp.json`. Reopening a project is a no-op for the filesystem (PRD and template directories are seeded lazily on first use, not at init). The "Restore Default" context-menu action on each seeded command is the explicit opt-in for pulling updates to the bundled body.

**File → Re-initialize Project** re-runs init on the selected root — handy when the app updates and an existing project needs `.mcp.json` refreshed to point at the new bundled `orc`, or when the bundled defaults gain a new role.

### Subagent file format (authoritative)

Per Claude Code's [sub-agents spec](https://code.claude.com/docs/en/sub-agents.md). The files we write at init must be valid subagent definitions — a power user can then invoke them directly via `/agents` outside the Orchestrator PM flow. **This is a dual-use design**: the same `.md` file serves as (a) the role definition the PM reads before spawning a worker terminal, and (b) a Claude Code subagent any top-level Claude in the repo can delegate to.

```markdown
---
name: backend
description: Implements backend changes for a scoped task. Use when a PRD or feature request names server-side work (APIs, data models, business logic). Proactively reads the PRD section before touching code.
tools: Read, Edit, Write, Bash, Grep, Glob
model: inherit
---

<system prompt body — the agent's instructions>
```

**Frontmatter rules we must respect when generating defaults:**

- `name`: **required**, lowercase letters + hyphens only (so `backend`, `code-reviewer` — never `Backend` or `backend_worker`).
- `description`: **required**. Claude uses this to decide when to delegate. Include a trigger phrase ("use when", "proactively") so the agent is picked appropriately. Keep under ~200 chars for legibility.
- `tools`: comma-separated list (or YAML list). If omitted, the subagent inherits the parent's full toolset. **We should set this explicitly** on bundled defaults so the agent's capability surface is predictable.
- `model`: one of `sonnet`, `opus`, `haiku`, `inherit`, or a specific model ID. Default `inherit` unless we have a reason (e.g., `qa` might prefer `haiku` for speed).
- Frontmatter is strict YAML. Missing `name` or `description` causes load failure. Generated files must be validated before write.

**Gotchas for our initializer:**

1. **Name collision = project wins.** If a user has `~/.claude/agents/backend.md`, our project-level `.claude/agents/backend.md` takes precedence. Fine — project-specific customization should win.
2. **Subagents cannot spawn subagents.** This is the entire reason Orchestrator exists as a system: PM-spawned workers need to delegate further (spawn a test runner, a doc checker, a focused researcher), and only a standalone Claude instance in a terminal can do that. The `.md` file's dual use is real but the PM flow's use is load-bearing.
3. **Subagents don't inherit parent skills** — must list in `skills:` explicitly. We won't use skills in v1; just noting the behavior so we don't get confused later.
4. **File load timing.** Claude Code loads `.claude/agents/` at session start. If we write or update an agent while a session is running, the user needs `/agents` (or a fresh session) to pick it up. Relevant when our init runs against an already-open project — we should not assume a live Claude will see the new files instantly.
5. **`disallowedTools` runs before `tools`**, so if we ever ship both, mind the order. We will not ship both in v1.

### Object model inside the app

```mermaid
classDiagram
    class RootProject {
        +UUID id
        +String cwd
        +String? customTitle
        +Bool isGitRepo (cached)
        +[TerminalSession] children
        +displayTitle() String
        +refreshIsGitRepo()
    }
    class TerminalSession {
        +UUID id
        +String? cwd
        +String? customTitle
        +Bool isClaudeTerminal
        +String? claudeSessionID
        +String? worktreePath
        +String? worktreeBranch
        +String? worktreeForkedFrom
        +String? startupCommandPrefix
        +NarrationMode narrationMode
        +TerminalSession? parent
        +[TerminalSession] children
        +resume(...)
        +terminate()
    }
    class TerminalStore {
        +[RootProject] roots
        +SidebarSelection selection
        +RootProject? worktreeSpawnTarget
        +WorktreeCleanupTarget? worktreeCleanupTarget
        +addRoot(at:) throws
        +addChild(of:)
        +addClaudeChild(of:)
        +addWorktreeClaudeChild(ofRoot:base:hint:) throws
        +remove(_:)
    }
    class ControlServer {
        +Listener listener
        +[ObjectIdentifier:ClientConnection] connections
        +[UUID:Set~ObjectIdentifier~] subscriptions
        +dispatch(line:on:)
    }
    class Broker {
        +[UUID:[ChannelMessage]] messages
        +record(_: ChannelMessage)
        +recent(sessionID:, limit:)
    }
    class PRDStore {
        +list(inProject:)
        +read(ref:)
        +write(ref:, content:)
        +effectiveProjectPath(forCwd:)
    }
    class SubagentStore {
        +list(inProject:)
        +readByName(projectRoot:, name:)
        +renderTemplate(name:, placeholders:)
    }
    class SlashCommandsStore {
        +list(inProject:)
        +read(ref:)
        +write(ref:, content:)
        +restoreDefault(ref:)
    }
    class Worktrees {
        +create(repoPath:, hint:, base:)
        +mergeAndCleanup(...)
        +removeWithoutMerge(...)
        +localBranches(repoPath:)
        +hasRemoteBranch(repoPath:, branch:, remote:)
        +detectNodePackageManager(repoPath:)
        +isGitRepo(_:)
    }
    class ProjectInitializer {
        +initialize(projectRoot:)
        +seedSubagents(projectRoot:)
        +seedSlashCommands(projectRoot:)
        +mergeMCPConfig(projectRoot:)
        +ensureSessionStartHook(projectRoot:)
    }
    class Persistence {
        +load() LoadOutcome
        +save(_:)
        +backup(reason:)
        +listBackups()
        +restore(from:)
    }

    TerminalStore *-- RootProject
    RootProject *-- TerminalSession
    TerminalSession *-- TerminalSession : children
    ControlServer --> TerminalStore
    ControlServer --> Broker
    ControlServer --> PRDStore
    ControlServer --> SubagentStore
    ControlServer --> SlashCommandsStore
    ControlServer --> ProjectInitializer
    TerminalStore --> Worktrees
    TerminalStore --> Persistence
```

`RootProject` is a **project container**, not a terminal. It owns cwd, title, the cached `isGitRepo` flag (used to enable/disable the "New Worktree…" menu without per-render subprocess spawns — see "Render-cycle safety" below), and a subtree of `TerminalSession`s. It does not itself run a shell.

`TerminalSession` is the actual PTY-owner. Worktree-rooted Claude terminals carry the `worktreePath` / `worktreeBranch` / `worktreeForkedFrom` triple so the cleanup sheet knows what to merge into and what to delete.

## Engineering rules

These are load-bearing — break one and the app breaks in a way that's painful to debug. Each has at least one production incident behind it.

### Small components, not megafiles

`Sources/Orchestrator/ContentView.swift` is the canonical example. It grew to 1646 lines holding the sidebar tree, all row variants, the team section, the PRD section, the cleanup sheets, the channel log pane, and the welcome view. Every change touched one file; SwiftUI's diagnostics ("the compiler is unable to type-check this expression in reasonable time") got worse with every addition; every refactor risked smearing across unrelated concerns.

The refactor split it into small, **single-responsibility** view files under `Sources/Orchestrator/Views/`:

```
Views/
  SidebarView.swift              ~55 lines  — top-level list + sheet anchors
  ProjectPicker.swift            ~60 lines
  MCPStatusBar.swift             ~85 lines
  Sidebar/
    RootRow.swift                ~140 lines — root row + RootRowLabel + OpenInEditors catalog
    SessionRow.swift             ~100 lines
    TeamSection.swift            ~190 lines — TeamRow + NarrationModePicker
    PRDSection.swift             ~70 lines
    SubagentsSection.swift       ~105 lines
    SlashCommandsSection.swift   ~95 lines
    PromptExtensionRow.swift     ~35 lines
  Worktree/
    WorktreeSpawnSheet.swift     ~135 lines
    WorktreeCleanupSheet.swift   ~210 lines
  Detail/
    TerminalDetail.swift         ~45 lines
    ChannelLogPane.swift         ~185 lines — ChannelLogPane + ChannelLogRow
```

**Rules going forward:**

1. **One concern per file.** A row, a section, a sheet, a detail pane. If a file has both `SessionRow` and `TeamSection` and they're growing, split.
2. **~200 lines is the soft cap.** Above that, look for a sub-component to extract: a row inside a section, a header inside a sheet, a label inside a row. The cap exists because SwiftUI's compiler diagnostics degrade sharply on large view bodies; small files also keep `body` small enough that a reader can hold the whole thing in their head.
3. **Bundled helpers stay with their owner.** `OpenInEditors` lives in `RootRow.swift` because only `RootRow`'s context menu uses it; `NarrationModePicker` lives in `TeamSection.swift` because only `TeamRow` uses it. Moving them to a shared util is the wrong reuse — pulling a helper out is what you do when a *second* caller arrives.
4. **`ContentView.swift` is now a 98-line shell** that wires the toolbar/window. It must stay small. New sidebar features go in `Views/Sidebar/<feature>.swift`; new sheets go in `Views/<feature>/<feature>Sheet.swift`.

When tempted to "just add it to ContentView for now" — don't. The next person to touch the file pays for it.

### Sheet hoisting

`.sheet(item:)` (and `.sheet(isPresented:)`) **must not** be attached to a view that lives inside a `List` row, a `ForEach` element, or a `DisclosureGroup`'s content. Every body re-evaluation of the parent re-attaches the modifier; AppKit's sheet presenter sees an attach/detach churn and — when an open `Picker` (NSMenu) or context menu happens to be up — the sheet enters a dismiss → present loop that fires multiple times before settling. We hit this twice (worktree spawn sheet, worktree cleanup sheet) before adopting the rule.

The fix pattern is always the same: **hoist the sheet's identity to a stable parent**, ideally `SidebarView` itself, with the target stored as a `@Published` property on `TerminalStore`:

```swift
// In TerminalStore — keys the sheet by an Identifiable target
@Published var worktreeSpawnTarget: RootProject?
@Published var worktreeCleanupTarget: WorktreeCleanupTarget?

// In SidebarView — single, stable attachment
.sheet(item: Binding(
    get: { store.worktreeSpawnTarget },
    set: { store.worktreeSpawnTarget = $0 }
)) { sheetRoot in
    WorktreeSpawnSheet(root: sheetRoot, onDismiss: { store.worktreeSpawnTarget = nil })
}
```

Row-level context menus then write to the store (`store.worktreeSpawnTarget = root`) instead of toggling a local `@State`. The sheet attaches once to a view that doesn't churn, and the flicker is gone.

### Render-cycle safety

Two concrete classes of bug we've hit:

1. **Mutating `@Published` state from inside a SwiftUI `body`.** Triggers `-[NSWindow _postWindowNeedsUpdateConstraints]` during AppKit layout and crashes. `TerminalStore.selectedSession()` is reachable from `body`, so it dispatches resumes via `Task { @MainActor }` instead of mutating synchronously. `PRDStore.list(...)` / `SlashCommandsStore.list(...)` / `SubagentStore.list(...)` are deliberately **pure reads** — they're called from computed properties of section views and must remain side-effect-free.

2. **`dispatch_once` re-entry from inside `body`.** A `static let` lazy in Swift compiles to `dispatch_once`. If the once initializer spawns a `Process`, AppKit's view-graph re-enters during `Process.run()`, which re-evaluates the body, which hits the same lazy — same once token still locked → `BUG IN CLIENT OF LIBDISPATCH: trying to lock recursively` SIGTRAP. We hit this with `Worktrees.gitURL` after the worktree feature shipped.

   The fix:
   - Replace `static let` with `NSLock`-guarded `nonisolated(unsafe)` cache (no `dispatch_once`).
   - **Probe the filesystem before spawning a subprocess.** `Worktrees.resolveGitURL()` checks `/usr/bin/git`, `/opt/homebrew/bin/git`, `/usr/local/bin/git`, etc. before falling back to `which git`.
   - **Don't call subprocess-spawning code from `body`.** `RootProject.isGitRepo` is now a cached `@Published` Bool, refreshed on `addRoot` and after rehydrate via a detached Task; `RootRow` reads the cached flag.

**Rule of thumb**: anything touching `Process`, the filesystem in non-trivial ways, or `@Published` writes belongs in an explicit user action (button handler, sheet button, menu click) or a dispatched `Task` — never in a computed property of a view.

### Toolbar items must be tab-gated

Both top-level tabs are mounted at all times (ZStack-of-NavigationSplitViews — see "App tabs" above). SwiftUI **collects every `.toolbar { ToolbarItem { ... } }` modifier in the active scene**, regardless of the view's opacity, and renders the union into the window's NSToolbar. Without gating, the inactive tab's toolbar items leak into the active tab's titlebar:

- The Projects sidebar's `+ New Project` button appears on the Passwords tab.
- The Passwords sidebar's `Lock Vault` button appears on the Projects tab.

The fix is structural, not a flag: every `ToolbarItem` is wrapped in `if store.currentTab == .<my-tab>`, so the system only sees toolbar items belonging to the active tab.

```swift
.toolbar {
    if store.currentTab == .projects {
        ToolbarItem {
            Button("New Project…", systemImage: "plus") { ... }
        }
    }
}
```

**The 1×1 placeholder gotcha.** When a tab has no real toolbar item to show (e.g. the locked-vault state of the Passwords tab before the phone-link probe finishes), the temptation is to drop in a `Color.clear.frame(width: 1, height: 1)` to "keep the toolbar mounted." It doesn't work — the **NSToolbar height is determined by its tallest item**, so a 1pt placeholder collapses the strip to zero and the sidebar content slides up under the traffic lights. Always provide a **real, full-sized button** for every state. The locked-vault toolbar uses a real `Button` wired to a useful action; the unlocked-vault toolbar uses "Lock Vault." Both are `Label`-sized, so the strip stays at the same height as the Projects tab's `+ New Project`.

**Auto-injected sidebar-toggle leak.** Each `NavigationSplitView` adds a sidebar-toggle button to its toolbar automatically. With ZStack-mounted tabs that toggle leaks the same way the explicit ToolbarItems do. The remedy is `.toolbar(removing: .sidebarToggle)` on each `NavigationSplitView` — both tabs declare it, so neither leaks.

### Toolchain pinning

`Package.swift` is pinned to `swift-tools-version: 6.2` and `platforms: [.macOS(.v26)]`, but **every Swift target sets `swiftSettings: [.swiftLanguageMode(.v5)]`** — we want the modern SDK and toolchain features without Swift 6's strict-concurrency checking opting us in to a codebase-wide annotation refactor.

Why: Swift 6's strict mode treats every `Task { ... }` capture, every `@Published` mutation across an actor hop, every cross-thread closure as an error. The codebase predates strict concurrency; flipping it to v6 produces hundreds of `sending 'X' risks causing data races` diagnostics that aren't real bugs (they're "the compiler doesn't know this is safe" warnings under our existing patterns). We'll opt in to v6 deliberately, file-by-file, when each target is genuinely ready — not by accident as a side effect of bumping tools-version.

```swift
let swiftLanguageMode: SwiftLanguageMode = .v5

.target(
    name: "OrchestratorShared",
    path: "Sources/OrchestratorShared",
    swiftSettings: [.swiftLanguageMode(swiftLanguageMode)]
),
```

**The macOS 15 / `String(contentsOf:)` rule.** macOS 15 deprecated `String(contentsOf: URL)` in favor of `String(contentsOf: URL, encoding: Encoding)`. Every call must pass `encoding: .utf8` explicitly — this is what we generate, this is what every project artifact (PRDs, subagents, slash commands, prompt extensions) is. Treat the deprecation as an error in code review even if the compiler only warns: a future SDK is going to remove the implicit overload.

### Persistence migration discipline

The state file (`~/Library/Application Support/Orchestrator/state.json`) is the user's open-projects list, terminal tree, custom titles, last-known cwds, and worktree fields. **Losing it is a P0** — we lost a user's eight projects to a thoughtless schema bump and the recovery path was reading `state.legacy.json` by hand.

The discipline:

1. **Frozen versioned snapshots.** When a schema bump is unavoidable, freeze the previous shape as a versioned struct: `PersistedSessionV4` becomes immutable forever; the new `PersistedSessionV5` is the live shape.
2. **Explicit migration functions.** `migrateV4toV5(_:)` takes a V4 and returns a V5. No silent rotate-and-wipe. No "just delete state.json on schema mismatch".
3. **Additive fields don't bump the schema.** New optional fields (e.g. `worktreeForkedFrom: String?`) are decoded with a default and don't require a migration. The schema bumps only when the **shape** changes (renamed field, removed field, restructured nesting).
4. **Backups before risk.** `Persistence.backup(reason:)` writes a timestamped `state.json.backup-<ISO8601>-<reason>.json` before any migration or destructive operation. Backups are never overwritten — listing is by glob, restore is via the **File → Restore from Backup…** menu.
5. **`LoadOutcome` is observable.** `Persistence.load()` returns `.empty` / `.loaded` / `.migrated(from:)` / `.failed(reason:, backupPath:)` / `.fromFuture(version:)`. `TerminalStore` surfaces `.failed` and `.fromFuture` via NSAlert with the backup path so the user can recover, instead of silently starting empty.

When in doubt, write the migration. The cost of an unused migration function is a few KB of source. The cost of data loss is a user opening the app to find their work gone.

## What's built

Everything below is shipping in `main` today. Anything not listed is either explicitly out of scope (next section) or hasn't surfaced as a real need yet — file an issue or a PRD if it should.

**Foundations**
- Terminal tree with PTY-per-session (SwiftTerm + `forkpty`), cwd tracking via `proc_pidinfo` polling on the shell pid (with OSC 7 as a secondary path; both funnel into a shared `applyCwd` closure).
- `HostingView` reparenting (`Sources/Orchestrator/Views/Detail/TerminalContainer.swift`): the session permanently owns its `TerminalHostView`; the SwiftUI container reparents it as a single subview. Never recreate the terminal view — that would kill the PTY + scrollback. `setSession` defers `makeFirstResponder` by one runloop tick so keystrokes route after reparent.
- Paused-resume persistence: on launch every session rehydrates **paused** (no view, no shell) and resumes lazily when selected. Resume = fresh shell in the persisted cwd, falling back to `$HOME` if the dir is gone.
- Single shared AF_UNIX control socket at `~/Library/Application Support/Orchestrator/control.sock`. JSON-lines protocol; `Request {id, cmd, args?}` / `Response {id, ok, result?, error?}` / `Event {event, data}`. Reads use `DispatchIO(.stream, ...)` (kqueue read sources don't fire on AF_UNIX stream fds on macOS — see the `ClientConnection.start` comment). Writes also use `DispatchIO.write`; raw `Darwin.send` was dropping the tail of >16KB responses on the non-blocking fd.
- `orc` CLI + `orc mcp` stdio server bridging Claude Code to the control socket. `ORCHESTRATOR_SESSION_ID` missing is tolerated (zero UUID fallback) so the server still stands up when Claude Code is launched outside an Orchestrator terminal — tools that need a live session fail at the app level, not at startup.
- MCP server uses the official [swift-sdk](https://github.com/modelcontextprotocol/swift-sdk) (`MCP` product). Earlier hand-rolled JSON-RPC implementation hung Claude Code's `initialize` for 30s consistently.
- Claude Code Channels capability (`experimental.claude/channel`) declared in `initialize` so channel pushes surface as user messages in worker conversations.

**Project model**
- `RootProject` owns a stable UUID, `cwd`, `customTitle`, and a subtree of `TerminalSession`s. The cached `isGitRepo` flag is refreshed on `addRoot` and after rehydrate (via a detached `Task`), so the "New Worktree…" menu can read it from `body` without spawning git.
- Toolbar `+` and **File → New Project…** open `NSOpenPanel`, then `ProjectInitializer.initialize(projectRoot:)` runs. Picking an already-registered folder surfaces an `NSAlert("Project already open")` and does not re-scaffold.
- `ProjectInitializer` creates `.claude/agents/{backend,frontend,review,qa}.md`, `.claude/commands/{orc-prd,orc-pm,orc-commit}.md`, the SessionStart hook in `.claude/settings.local.json`, and the `orchestrator` entry in `.mcp.json` (preserves siblings; resolves the bundled `orc` path from `ORCHESTRATOR_BIN` or `CommandLine.arguments[0]`). The PRD directory is seeded lazily on first use, not at init. Idempotent and additive — never overwrites user edits.
- **File → Re-initialize Project** re-runs init on the selected root.
- **File → Restore from Backup…** lists recent `state.json.backup-*.json` snapshots and restores one in-place (writes a fresh backup of the current state first).
- `⌘T` creates a terminal under the selected group.

**Persistence**
- `state.json` at `schemaVersion=5` (current). Frozen versioned snapshots: `PersistedSessionV4`, `PersistedSessionV5`. `migrateV4toV5(_:)` runs on load when needed and writes a backup before applying.
- `Persistence.backup(reason:)` writes a timestamped `state.json.backup-<ISO8601>-<reason>.json`. Never overwrites — every backup is unique. `listBackups()` + `restore(from:)` back the File menu entry.
- `LoadOutcome` is observable (`.empty` / `.loaded` / `.migrated(from:)` / `.failed(reason:, backupPath:)` / `.fromFuture(version:)`). Failures surface via NSAlert with the backup path.

**Spawning Claude workers**
- `new_claude_terminal` MCP tool — the only spawn primitive exposed to Claude. Boots Claude Code with `--dangerously-load-development-channels server:orchestrator`; inherits the parent's cwd; auto-subscribes to the channel; appends `<projectRoot>/.claude/prompt-extension.md` via `--append-system-prompt` when present.
- `new_terminal` is **not** exposed as an MCP tool (still a control-socket command for the sidebar UI). Eliminates a class of "PM accidentally spawns a non-Claude shell" bugs.
- Captured Claude session id flows back via the SessionStart hook → control socket; persisted on the `TerminalSession` and used for `--resume` when the terminal rehydrates.
- Login preserved: spawned Claudes read `~/.claude.json` and Keychain credentials normally — no `CLAUDE_CONFIG_DIR` isolation.

**Worktrees** (`Sources/Orchestrator/Worktrees.swift`)
- "New Worktree Claude Code Terminal Here…" on the root row context menu. The spawn sheet picks a base branch (defaults to last-used-for-this-project, then current branch) and creates a sibling-folder checkout at `<projectParent>/<projectFolderName>-worktrees/<slug>-<short>` on a fresh `worktree/<slug>-<short>` branch. Picker filters out throwaway `worktree/*` branches.
- **Node.js auto-install**: detection by `packageManager` field (Corepack) → lockfile precedence (pnpm > yarn > bun > npm). When detected, the spawn chains `<pm> install && claude ...` via PTY — install output streams to the user; Claude only boots on success.
- **Cleanup sheet** (Team-row context menu, "Merge & Cleanup Worktree…"): merges `worktree/<slug>-<short>` `--no-ff` back into the persisted fork branch, removes the worktree, optionally deletes the local branch, and — when the remote actually has the branch (probed via `git ls-remote --exit-code --heads`) — exposes an opt-in "Also delete remote branch" toggle that runs `git push origin --delete <branch>`.
- **Delete without merging** for throwaway work: NSAlert-confirmed, runs `git worktree prune` first to clear stale admin entries, force-removes the worktree if the dir still exists, force-deletes the local branch (throws if the branch refuses to delete for any reason other than "already gone").
- Both spawn and cleanup sheets are **anchored on `SidebarView`**, not on the row — see "Sheet hoisting" rule above.

**Channel + observation**
- `Broker` records every channel message in a 50-entry ring buffer per session (inbound + outbound), tracks unread counts, publishes `runningAgentIDs` (sessions with a live subscriber).
- **Sidebar split: Terminals vs Team.** Under each root row, the **Terminals** section lists plain shells only; the **Team** section lists every Claude terminal with live presence dots + unread badges + per-row narration mode picker. A terminal becomes a "Claude terminal" when spawned via `new_claude_terminal` OR when a plain shell under it ever subscribes (sticky flag).
- **Channel log pane** below the terminal in the detail view — read-only transcript of in/out messages with timestamp, direction, type chip (task=blue, result=green, status=orange, question=purple, interrupt=red), tap to expand. Auto-scrolls.
- Cooperative `cancel_task` MCP tool sends an `interrupt` channel message; bundled subagents are taught to stop and ack with a `result` tagged with the original task id. PM falls back to `close_terminal` if the worker doesn't honor the cancel.
- **Narration**: per-Claude-terminal `NarrationMode` (`off` / `endOfTurn` / `everyStop`) drives the local narrator voice (`Narrator`). `Narrator.stop()` interrupts mid-speech on mode change.
- `send_agent_message` MCP tool: loads `<recipient>.md` from `<projectRoot>/.claude/agents/`, strips the frontmatter, substitutes `{{UPPER_SNAKE}}` placeholders, auto-injects `{{MANAGER_ADDRESS}}` (sender's `name:first-8-hex`) and `{{ROLE}}` (recipient's display title), and rejects with a structured error if any placeholder remains unresolved. No partial sends. The placeholder regex is `\{\{[A-Z_][A-Z0-9_]*\}\}` — lowercase or mixed-case `{{...}}` literals in the body are treated as text, not placeholders.

**PRDs / Subagents / Slash Commands / Prompt Extension**
- **PRDs**: each root row has a clickable PRDs header. Sidebar shows active PRDs only; the index page (split view) holds active + done with `localizedStandardContains` search. PRD editor: `WKWebView` + `MarkdownRenderer` (~200 LOC, no external markdown dep) for preview, `TextEditor` + 400ms debounced autosave for edit. `create_prd` / `read_prd` / `update_prd` / `move_prd` / `delete_prd` / `list_prds` MCP tools default `project_path` to the calling session's cwd.
- **Subagents**: collapsed-by-default Subagents section under each root, listing `<projectRoot>/.claude/agents/*.md`. Same edit pattern as PRDs (preview / edit toggle, 400ms debounced autosave). `SubagentFrontmatterParser` (zero deps) validates frontmatter on write and parses it on read; malformed files are flagged in the sidebar instead of crashing. Bundled defaults (`backend`, `frontend`, `review`, `qa`) shipped as Swift string constants in `DefaultSubagents.swift`. The PM uses these files both as Claude Code subagent definitions AND as templates for `send_agent_message`.
- **Slash Commands**: collapsed-by-default Slash Commands section. Files at `<projectRoot>/.claude/commands/*.md` — standard Claude Code project commands, **hot-reloaded** within the session (contrast: subagents require a Claude Code restart). Filesystem watcher (`DispatchSource.makeFileSystemObjectSource`) refreshes the sidebar on external edits. Per-row "Restore Default" pulls in the bundled body for `orc-prd`/`orc-pm`/`orc-commit`. `list_commands` / `read_command` / `create_command` / `update_command` / `delete_command` MCP tools.
- **Prompt Extension**: leaf row "System Prompt" under each root opens `PromptExtensionDetailView` (preview/edit, 400ms debounced autosave). `<projectRoot>/.claude/prompt-extension.md` is appended to every Orchestrator-spawned Claude via `--append-system-prompt`. Edits affect the next spawn.

**Localhost subdomains**
- Vendored `setup-local-https.sh` + lib tree at `Sources/Orchestrator/Resources/localhost-subdomains/`, bundled into `.app/Contents/Resources/`.
- `list_localhost_subdomains` MCP tool — pure read of `~/.local/dev-certs/{Caddyfile|nginx.conf}` + `domains.txt`.
- `create_localhost_subdomain` MCP tool — spawns a top-level plain shell, feeds `<script> https://<sub>.localhost localhost:<port>` into the PTY 250ms after spawn so the user can answer sudo prompts in that terminal.

**On-demand slash commands** (seeded into `<projectRoot>/.claude/commands/`)
- `/orc-prd` — interactive PRD/bug-fix authoring; writes via the `create_prd` MCP tool.
- `/orc-pm [task]` — multi-agent Project Manager protocol; spawns workers via `new_claude_terminal`, dispatches via `send_agent_message`, listens for results on the push channel. **Forbids polling `get_messages`.**
- `/orc-commit` — **project-agnostic** SemVer-aware commit + push helper. Inspects the working tree, picks major/minor/patch, bumps the version in whichever ecosystem version file is present (Node `package.json`, Python `pyproject.toml` / `setup.py`, Rust `Cargo.toml`, Go `version.go`, JVM `gradle.properties` / `pom.xml`, .NET `*.csproj`, PHP `composer.json`, Ruby `Gemfile.lock` / `*.gemspec`, Elixir `mix.exs`, Dart `pubspec.yaml`, Swift `Info.plist`, generic `VERSION` / `version.txt`), commits with a Conventional Commit prefix, and pushes the current branch.

**First-run UX**
- Empty state shows `WelcomeView` in the detail pane with a single "Open a Project Folder…" CTA.
- Sidebar **MCP status strip** probes the shared control socket every 3s — opens a fresh client, round-trips `list_agents`, shows online/offline + latency + the failure reason. Proves the in-process listener is alive (does **not** prove `orc mcp` subprocesses can connect).

**App tabs (Projects / Passwords)**
- Bottom-bar `AppTabsBar` (40pt) with one button per `AppTab` case (`projects`, `passwords`). Selection persisted via `TerminalStore.currentTab`.
- `tabContent` is a ZStack of two `NavigationSplitView`s; both stay mounted so per-view `@State` (sidebar tree expansion, search text, terminal `HostingView` parent) survives tab switches.
- Both NavigationSplitViews use `.toolbar(removing: .sidebarToggle)` and gate their explicit `ToolbarItem`s on `currentTab == <my-tab>`. Every state of every tab provides at least one **real, full-sized** `Button` so the NSToolbar height is identical across tabs.

**Password vault**
- Local-first, zero-knowledge. Argon2id (3/65536 KiB/4) KDF + AES-256-CBC; per-record IV; base64(iv || ciphertext) wire format. Vault file at `~/Library/Application Support/Orchestrator/vault/orchestrator.vault` (SQLite + 512-byte JSON header).
- Schema v1: `groups` / `entries` / `custom_fields` / `attachments`. Soft delete via `deleted_at`. **`groups` always carries a sentinel row with `id=""`** to satisfy `entries.group_id NOT NULL` for entries with no explicit group.
- `PasswordManagerViewModel` is a `@StateObject` on `OrchestratorApp` so the ControlServer's password handlers (`password_search` / `password_fill` / `password_save`) hit the same instance the UI binds to.
- Touch ID via `LocalAuthentication`. Master password lives in Keychain only when biometrics are enabled (one item, ACL-bound). `requirePasswordNextUnlock` after explicit lock so the next unlock falls back to typed entry.
- Sidebar UI: search row (token-AND across title / username / url / notes), entries list (`.listStyle(.sidebar)`), per-row icon heuristics (bank → `building.columns.fill`, github → `chevron.left.forwardslash.chevron.right`, etc.), TOTP badge when configured. Lock-screen and create-vault states use the same chrome.
- **Phone sync**: every CRUD mutation also replicates to the phone link's hub store (`VaultSyncChannel`); unlock pulls the phone's changes. Settings → iPhone pairs the phone.

**Browser extension + native messaging host**
- `Sources/orc/native-host.swift` implements the Chrome NativeMessaging stdio framing (4-byte LE length + JSON body); the host opens a control-socket client and proxies `password_search` / `password_fill` / `password_save` to the live `PasswordManagerViewModel`.
- `BrowserExtensionInstaller.updateManifestIfNeeded()` runs on every `applicationDidFinishLaunching` so the manifest's `path` field always points at the current bundled `orc` (otherwise `make app` would orphan the extension to a stale `.build/.../orc`).
- Vault must be unlocked for the host to return entries. The master password is never proxied through the host — the user types it in the actual app window.

**Toolchain**
- `swift-tools-version: 6.2`, `platforms: [.macOS(.v26)]`, every Swift target pinned to `.swiftLanguageMode(.v5)`. Going to v6 mode is opt-in per target, on a future cleanup pass.

## Explicitly out of scope (for now)

- Multi-machine orchestration. Tempting, orthogonal, different product.
- Non-Claude agents (Codex, Gemini, etc.). The channel protocol is Claude-specific; generalizing is a meaningful rewrite with no demand yet.
- Agent auto-scheduling or work queues. The PM agent *is* the scheduler.
- Persistent channel history beyond the 50-message ring buffer. Add when someone loses a message they wanted to keep.
- Code signing, notarization, DMG distribution. Personal-use app; ad-hoc signing is sufficient.
- Multi-step onboarding tour. The welcome pane and one-button CTA are the entire intro.

## What's next

No fixed phase plan. New work lands as PRDs (under `~/Library/Application Support/Orchestrator/prds/<encoded-cwd>/`), authored via `/orc-prd`, dispatched via `/orc-pm`. Likely candidates the moment they bite:

- **Persistent channel history** — promote the 50-message ring to a per-project log on disk if dogfooding loses messages we want to keep.
- **Worker cancellation observability** — surface "interrupt sent / waiting for ack" state in the Team section so the human can see whether a cancel was honored.
- **Subagent richer editor** — frontmatter form fields (name, description, tools, model) above the body editor instead of raw YAML, since hand-editing YAML invites the validator to bite.
- **Agent address book CLI** — `orc agents` already exists; gain a `--watch` flag that streams the channel like `orc recv`, scoped to a project.

When one becomes painful, write the PRD. The architecture above is the contract; the rest is iteration.
