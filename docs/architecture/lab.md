# Orchestrator Lab

A second Orchestrator that runs **beside** the daily driver, built from this
tree, for trying UI changes on your real projects without touching `/Applications/Orchestrator.app`.

## Commands

| Command | Does |
|---|---|
| `make lab` | `make app`, re-bundles the result as `OrchestratorLab`, signs it like `install`, swaps it into `/Applications/OrchestratorLab.app`, opens it. On the first run it also seeds the Lab (below). Only ever kills the Lab's own process. It opens behind (`open -g`), so the user's focus stays where it is; `make lab LAB_FRONT=1` brings it forward (an agent driving the Lab: knowledge document `driving-lab-from-an-agent`). |
| `make lab-seed` | Copies the daily driver's projects into the Lab (the Lab must be quit). Backs up the Lab's `state.json` first. |
| `make lab-reopen` | Relaunches the installed Lab without rebuilding, behind like `make lab` (`LAB_FRONT=1` for in front). |

Both open the Lab through `scripts/lab-open.sh`, which drops the caller's `CLAUDE*` and `ORCHESTRATOR_*` variables first: `open` hands the caller's environment to the app, and from an agent terminal every Lab agent then inherited the agent's own `CLAUDE_CODE_SESSION_ID`, `CLAUDE_CODE_CHILD_SESSION`… (Claude Code: "Transcript saving is off — inherited CLAUDE_CODE_…"). Open the Lab by hand the same way: `scripts/lab-open.sh open -g -F /Applications/OrchestratorLab.app`. `-F` skips macOS window restoration: without it a Lab that was killed comes back with no window until ⌘N (found 2026-12-01; both targets pass it).

Running it from an agent terminal is safe: it never stops the daily driver,
so it does not break the "never restart the Orchestrator" rule.

## How it is isolated

Same binary as `make app`. The bundle differs in `CFBundleName`
(`OrchestratorLab`), bundle id (`com.orchestrator.OrchestratorLab`), display
name and icon (`scripts/lab-icon.swift` adds an orange LAB band).

- **Persistence** comes from `AppSupportNamespace`: state.json, sockets,
  logs, hooks dir, vault, Security / PR / knowledge databases all
  live under `~/Library/Application Support/OrchestratorLab/`. UserDefaults
  are separate because the bundle id is.
- **Machine-wide resources** the namespace can't isolate are switched off
  by `AppFlavor.isLab` (`OrchestratorShared/AppFlavor.swift`):

| Resource | Lab behaviour | Where |
|---|---|---|
| Global hotkeys (⌥Space, ⇧⌥Space, ⇧⌥0–9) | never registered | `GlobalHotkey.init` |
| The launcher's hotkeys | registered (`allowInLab`): the Lab stores its own, and opens on ⌃⌥Space where the daily driver uses ⌘Space | `LauncherController`, `LauncherHotkeys.defaultLauncher` |
| Phone link (one listener per Mac; the daily driver owns it) | never listens | `PhoneLinkHub.start` |
| Away from home (embedded Tailscale node) | runs when turned on (own state, hostname `…-lab`), but no phone can use it: the hub doesn't listen | `PhoneLinkRemote` |
| Browser native-host manifests | never installed or rewritten | `BrowserExtensionInstaller` |
| Security auto-fix agents (they open PRs) | queue never pumps (manual Fix still works) | `SecurityEngine.pumpAutoFix` |
| Security field reports (paid Grok calls, several per launch when many findings are open) | **not** switched off: they run on the Lab's own budget, beside the daily driver's. Settings ▸ Security turns them off for the Lab | `SecurityEngine.autoFieldReports` |
| The live wallpaper (desktop windows on every screen) | **not** switched off: the Lab runs its own helper with its own settings, off until switched on in its Wallpaper tab; while on it draws over the daily driver's | `WallpaperController` |
| Project `.claude/settings.local.json` hooks | left alone when the daily driver already set them, except the `orc homework` blocks a daily driver without the homework check never wrote: those are added | `ClaudeTerminal.ensureProjectHook` |

The hooks file needs no more than that: `orc` routes by
`$ORCHESTRATOR_SOCKET`, so a Lab agent calling the daily driver's `orc` still
reaches the Lab.

Two things follow when you test a hook change in the Lab (found 2026-11-13,
knowledge base analytics):

- **A Lab agent in the main checkout runs the daily driver's `orc`**, so it
  shows the installed build's hook behaviour, not this tree's.
- **A Lab agent in a worktree runs both.** A new worktree gets the Lab's
  `orc` in its own `.claude/settings.local.json`, and Claude Code also runs
  the main checkout's hooks for a worktree session. It merges two hooks only
  when their command text is identical, and here the paths differ. So every
  hook event reaches the Lab twice: once from each `orc`. Counters fed by
  hooks (an agent's tool calls in knowledge base analytics) read double in
  the Lab; the daily driver, with one `orc` path, counts once. To see one
  hook only, copy the main checkout's `settings.local.json` over the
  worktree's (then the old `orc` runs alone).
- **A Lab-only project keeps whatever hooks its file had** until a Lab agent
  starts there. run-is-fun lives only in the Lab's `state.json`, and its
  June file's `orc claude-session` failed every Lab agent's SessionStart
  ("SessionStart:startup hook failed"). The stale-block prune
  (`docs/architecture/project-setup.md`) now runs in the Lab too.
- **"server:orchestrator · no MCP server configured with that name"** under
  a Lab agent's channels banner is Claude Code's, and channel pushes still
  arrive. Knowledge document `claude-launch-startup-chain`.

## Shared on purpose

- **Keychain secrets** (`Secrets`, env sets): the Lab reads the same items
  so agents have their API keys. Saving a secret in the Lab's Settings
  changes it for the daily driver too.
- **The projects themselves**: worktrees, branches, files and commits made
  from the Lab are real.
- **Claude conversations are not shared**: the seed drops every
  `claudeSessionID`, so a Lab agent (resumed when its tab is opened) starts a
  new conversation in the same place instead of a second Claude on the one
  live in the daily driver.

## The seed

`scripts/lab-seed.sh` copies `state.json` (minus Claude conversation ids), `claude-profiles.json`,
`grok-agents/`, `pr-review/`, `hooks/`, `templates/` and `prds/`. It never
copies reminders or phone alarms (they would fire twice), the vault, the
Security / PR databases, notes, the knowledge base, logs or sockets.

## Lab-only UI

Gate code that should ship only in the Lab with `AppFlavor.isLab`, so main
stays releasable and `make install` keeps the daily driver unchanged. Remove
the gate when a change graduates (the Projects redesign graduated on
2026-10-23: worktree picker, session tabs, empty checkout screen, animated
split; the Databases tool window the same day). Lab-only now: the Video tab
(`AppFeature.isAvailable`, `Sources/Orchestrator/Views/Video/CLAUDE.md`); its
workspace `<App Support>/OrchestratorLab/video/` is not part of the seed.

## Light and dark

View → Appearance (System / Light / Dark, `AppAppearance`) pins either
app's appearance without switching the Mac. The Lab keeps its own choice
(its own defaults domain), so it can sit in the other one beside the daily
driver; from a script: `defaults write com.orchestrator.OrchestratorLab
appearance dark` (or `light`; delete the key for System) and `make lab-reopen`.

## Signing

Signed with the same stable identity as `install` (ADR 0004) so TCC grants
and keychain "Always Allow" survive Lab rebuilds. That makes the Lab a
separate TCC principal (its own bundle id) that shares the team's keychain
partition, which matches the "shared on purpose" list above.
