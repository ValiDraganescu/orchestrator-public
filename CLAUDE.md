# CLAUDE.md

## Project

Native macOS app (SwiftUI + AppKit) whose core is a tree of terminal sessions per project. Each session runs the user's login shell (or Claude Code) over a PTY, rendered with [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm). We can't embed Terminal.app because macOS forbids reparenting another app's windows. Around that core sit ten reorderable tabs: Projects, Servers, Passwords, Assistant, Notes, Pull Requests, Security, Audio, Weather, Wallpaper (`AppTab`). ⌘1…⌘9 go to the first nine in the visual order.

- A project root is created at a chosen directory. Children inherit the parent's cwd. Closing a session (or typing `exit`) cascade-kills its children.
- cwd comes from `proc_pidinfo` polling, **not** OSC 7.
- Every project gets its own control socket. The `orc` CLI and its MCP stdio server (`orc mcp`) talk to the app through it, so every Orchestrator-spawned Claude has the orchestrator tools.

Domain vocabulary is in `CONTEXT-MAP.md` → `CONTEXT.md` (and per-context `Sources/<Target>/CONTEXT.md`). Decisions are recorded in `docs/adr/`.

## Package layout

SwiftPM (tools 6.2, macOS 26, Swift 5 language mode). Dependencies: SwiftTerm (vendored, `Vendor/SwiftTerm`), MCP swift-sdk, CryptoSwift, FluidAudio, SwiftTreeSitter + Neon + tree-sitter grammars (file viewer only).

| Target | Kind | Holds |
|---|---|---|
| `OrchestratorShared` | lib | wire protocol types, `AppSupportNamespace`, `FileDiff` (the diff model + parser) |
| `OrchestratorCore` | lib | nearly all logic: `TerminalStore`, `Session`, `Persistence`, `ControlServer`, reminders, dictation, notes, video watch, Grok, … + bundled resources (default skills/subagents, localhost-subdomains) |
| `OrchestratorUI` | lib | shared SwiftUI components (app shell, cards, chips, sidebar rows) |
| `OrchestratorPasswordManager` | lib | encrypted vault + phone sync (own `CONTEXT.md`) |
| `OrchestratorPullRequests` | lib | the Pull Requests tab's logic: `gh` access, PR lists, review records + findings, post payload (own `CONTEXT.md`) |
| `OrchestratorSecurity` | lib | CVE Watch: feeds, dependency inventory, findings, `cve_*` commands (own `CLAUDE.md`) |
| `OrchestratorDatabases` | lib | The Databases tool window: Postgres connections, console, Inbox, `db_*` commands (own `CLAUDE.md`) |
| `OrchestratorProjectDocs` | lib | the project docs: the `project-docs` branch checkout + auto-commit, feature / knowledge models, `ProjectDocsStore`, the `orc-docs://` page server (own `CLAUDE.md`) |
| `OrchestratorVideo` | lib | the Video tab's engine: `edit.json` (`VideoEdit`, the reel), the layered scene, the Core Image compositor, the player's composition, stills and the final file; shared with `orc video` (own `CLAUDE.md`) |
| `OrchestratorWeather` | lib | the Weather tab's model, still scenes, map and cards, shared with the iPhone app by file path; the scene paintings (`Resources/Paintings`) (own `CLAUDE.md`) |
| `OrchestratorSyntax` | lib | tree-sitter highlighted `CodeEditor` for the file viewer (grammars, queries, theme), its completion UI, and the one `DiffView` |
| `OrchestratorCodeIntel` | lib | code intelligence per worktree: language servers (our JSON-RPC client, pinned servers installed with pnpm), the tree-sitter symbol index, completion answers (own `CLAUDE.md`) |
| `CArgon2` | C lib | Argon2 KDF for the vault |
| `CTailscale` | binary | libtailscale (Go tsnet) as a static xcframework, built by `scripts/build-libtailscale.sh` (git-ignored) |
| `OrchestratorTailnet` | lib | the phone link's away-from-home route: an embedded Tailscale node, its loopback pipes, `PhoneLinkRemote` (own `CLAUDE.md`); linked by the app only, never `orc` |
| `Orchestrator` | exe | the GUI app: `OrchestratorApp`, `AppState`, `ContentView`, `Views/<Tab>/…` |
| `FlowWallpaper` | exe | the live wallpaper helper, bundled at `.app/Contents/Helpers/FlowWallpaper.app` and driven by the Wallpaper tab (own `CLAUDE.md`) |
| `orc` | exe | CLI + MCP server + native-messaging host, bundled at `.app/Contents/MacOS/orc` |
| `DesignLab` | exe | UI prototyping sandbox (`make designlab`), not shipped |

Outside SwiftPM: `OrchestratoriOS/` (iOS companion: vault + reminder alarms), `idea-plugin/` (IntelliJ front end for `orc adopt`), browser extension (`make extension`). The `Tests/` targets are still in the tree, but they are no longer run, fixed or added to (Rules: no automated tests).

## Commands

- `make install`: **the daily-driver flow, and the ONLY Orchestrator you run.**
  - Builds a release `.app` with `orc`, signed with this machine's stable "Apple Development: …" identity (found in the keychain; `local.mk`, git-ignored, can name one as `DEV_IDENTITY`). If that identity is missing it falls back to the self-signed "Orchestrator Dev", then to ad-hoc (ADR 0004).
  - Installs to `/Applications/Orchestrator.app` with an atomic `mv` swap, never `rm -rf` under a live grant, then reopens it. Build, staging and re-sign all run before the running app is killed, so downtime is about 2s.
  - The stable path and designated requirement keep keychain ACLs and TCC grants across reinstalls.
  - Use it after any `orc` change: every Claude launch's `--mcp-config` points at the bundle's `orc`.
  - Every step prints `::orc::timing <step> <s>` and is appended to `.build/build-timings.log` (`scripts/step-time.sh`), so a slow install shows which step grew.
- `make build` / `swift build`: compiling to check for errors is fine. `make gate`, `make test-fast` and `swift test` are not run: no automated tests (Rules).
- `make lint` (`scripts/lint.sh`): grep rules for crashes we've shipped (e.g. no `Dictionary(uniqueKeysWithValues:)`, which traps on a duplicate key). `build`, `app` and `run` run it first. Add a rule there when a crash class recurs.
- `make run` (`swift run Orchestrator`, unbundled — no TCC-stable identity).
- `make app`: release build + bundle into `.build/` only. Building block for `install`.
- `make relaunch` / `make reopen`: rebuild-and-relaunch / relaunch without rebuilding the `.build` bundle. Dev only; `relaunch` `rm -rf`s the bundle.
- `make lab` / `make lab-seed` / `make lab-reopen`: Orchestrator Lab, a second app (`/Applications/OrchestratorLab.app`, namespace `OrchestratorLab`) that runs beside the daily driver on a copy of your projects. Gate Lab-only UI with `AppFlavor.isLab`. Safe to run from an agent terminal: it never touches the daily driver, and `lab` / `lab-reopen` open the Lab behind, so the user's keyboard focus stays put (`LAB_FRONT=1` brings it forward). Never open it with a bare `open` (that takes focus): `scripts/lab-open.sh open -g -F /Applications/OrchestratorLab.app` (`-F`: without it a killed Lab comes back with no window). See `docs/architecture/lab.md`.
- `make test-app` / `make test-relaunch`: the `OrchestratorTest.app` sibling bundle (`com.orchestrator.OrchestratorTest`). Every App Support path derives from `AppSupportNamespace.name`, so it lives under `~/Library/Application Support/OrchestratorTest/` with zero cross-talk.
- `make dictation-bench`: scores the dictation model pass (see Assistant).
- `make release NOTES=<file>` (`scripts/release.sh`): publishes this commit. The source goes to the public repository (`ValiDraganescu/orchestrator-public`, an export of HEAD scanned for personal data; `.release-scan`, git-ignored, adds patterns) and the notarized `make dist` zip becomes a GitHub release there. Releases are never created on this, the private, repository. `DRY_RUN=1` exports and scans only.
- `make codesign-setup`: one-time setup that mints the "Orchestrator Dev" fallback identity. `make tcc-reset [TCC=…]`: resets TCC grants.
- `make extension`, `make designlab[-app|-relaunch]`, `make treemap-proto ROOT=…`, `make clean`.

## Where the detail lives (read before touching that area)

Claude Code loads a nested `CLAUDE.md` automatically when you read files in its directory. The `docs/architecture/` files are not auto-loaded. **Read the matching file before changing that code.**

| Area | Doc |
|---|---|
| Persistence (`state.json`, schema migration, watcher), `Session`, terminals, cwd tracking, shell env | `docs/architecture/persistence-and-terminals.md` |
| `ControlServer`, socket commands, Channel, `send_agent_message`, `compact_terminal` | `docs/architecture/control-plane.md` |
| `ProjectInitializer`, subagents, skills, prompt extension, Bash denylist hook | `docs/architecture/project-setup.md` |
| `Worktrees.swift`, worktree spawn/cleanup sheets | `docs/architecture/worktrees.md` |
| What the app ships beside its code (ffmpeg, ffprobe, uv in `Contents/Helpers/bin`, `scripts/build-helpers.sh`, their licences in `Contents/Resources/Licenses`; the video engine's ported transitions; the video workspace's tools and skill) and what it deliberately doesn't (models, yt-dlp, the agent CLIs); localhost subdomains | `docs/architecture/bundled-tooling.md` |
| Orchestrator Lab (parallel app, `AppFlavor`, what it switches off, the seed) | `docs/architecture/lab.md` |
| `orc` CLI, `orc mcp`, `orc adopt` / external sessions | `Sources/orc/CLAUDE.md` (+ `idea-plugin/CLAUDE.md`) |
| Projects tab: toolbar project picker + starred chips, worktree picker, sidebar (files), session tabs + "+" menu, empty checkout screen, animated file / terminal split, per-project navigation, Debug Mode | `Sources/Orchestrator/Views/Projects/CLAUDE.md` |
| Pull Requests tab: project picker, PR list + detail, review workspace (findings · diff · reviewer terminal), compose + post | `Sources/Orchestrator/Views/PullRequests/CLAUDE.md` |
| Assistant tab, voice I/O, dictation, narrator | `Sources/Orchestrator/Views/Assistant/CLAUDE.md` |
| Reminders + phone alarms (AlarmKit on the iPhone) | `Sources/OrchestratorCore/Reminders/CLAUDE.md` |
| iOS Weather tab (Open-Meteo forecast, painted seasonal scenes with live weather over them, radar + forecast map, severe-weather alerts, next-hour rain, averages, day details, notifications, Home / Lock Screen widgets, Shortcuts weather wallpaper, red-warning Live Activity) | `OrchestratoriOS/OrchestratoriOS/Weather/CLAUDE.md` |
| Mac Weather tab (sidebar of places with My Location, search + preview, the page over the painting in one or two columns, the map in the pane, the day details sheet, refresh on show and ⌘R; the moving weather in `Views/Weather/Scene/CLAUDE.md`) | `Sources/Orchestrator/Views/Weather/CLAUDE.md` |
| Weather code shared by the iPhone and the Mac (`OrchestratorWeather`: what is shared, the UIKit / AppKit seams, `weatherSceneMotion` (no per-frame SwiftUI on the Mac), Mac storage under `AppSupportNamespace`, the paintings folder and its loader, how to add a painting) | `Sources/OrchestratorWeather/CLAUDE.md` |
| Wallpaper tab (the live wallpaper on every desktop: particle flows, nebulae, Lenia, Reef Aquarium, Sea Floor; a helper process started by the app, its controls sent to the tab, the standalone Flow Wallpaper's settings taken over) | `Sources/Orchestrator/Views/Wallpaper/CLAUDE.md` (tab, controller, wire) + `Sources/FlowWallpaper/CLAUDE.md` (the helper) |
| Launcher (⌘Space from any app: apps, files from our own index of the home folder, a calculator, Raycast's window layouts with a hotkey each; a panel that never activates the app) | `Sources/Orchestrator/Views/Launcher/CLAUDE.md` |
| Remote control of the paired iPhone from the Mac (XCUITest runner + `devicectl` file transport; iPhone Mirroring is off in the EU) | `OrchestratoriOS/Remote/CLAUDE.md` |
| Phone link: the iPhone syncs the vault + alarms straight with the Mac on the same Wi-Fi (TLS-PSK, Bonjour, pairing QR, hub store; no server) | `Sources/OrchestratorCore/PhoneLink/CLAUDE.md` |
| Away from home: the phone link over the user's tailnet with Tailscale embedded in both apps (libtailscale build, `TailnetNode`, Settings → iPhone, the phone's route) | `Sources/OrchestratorTailnet/CLAUDE.md` |
| Notes tab | `Sources/OrchestratorCore/Notes/CLAUDE.md` |
| Audio tab: the app's one player for audio and video (YouTube downloads as MP3 / MP4, also from the extension's buttons on YouTube, visualizer, playlist with folder groups, shuffle / repeat, system Now Playing + media keys, background play, Autoplay / Auto-advance in the file viewer) | `Sources/Orchestrator/Views/AudioPlayer/CLAUDE.md` |
| Video tab (Lab only while it is designed: an agent edits a video with its own tools in a workspace folder; the tab plays the edit live with its timeline, footage, versions and the final file; nothing is edited by hand; a video can be for a project, its agent then one of the project's terminals, like a PR reviewer; a long video is scenes, each its own file, shown alone in the tab and rendered in parts kept between renders) and its engine (layouts, picture in picture, text, pictures, music, effects, animations, transitions; `orc video`) | `Sources/Orchestrator/Views/Video/CLAUDE.md` + `Sources/OrchestratorVideo/CLAUDE.md` |
| File watching of a checkout (`CheckoutWatcher`: one shared watch per checkout for the file tree, Changes, the code index and Security; nothing git ignores is watched, Reload from Disk for those; kqueue on spine folders, FSEvents on the rest) | `Sources/OrchestratorCore/CheckoutWatch/CLAUDE.md` |
| Input-lag + perf log (`input-lag.log`): stalls + auto-digested samples, tab/project/terminal switch timings, `PerfTrace` spans, main busy % | `Sources/OrchestratorCore/InputLag/CLAUDE.md` |
| Claude profiles | `Sources/OrchestratorCore/ClaudeProfiles/CLAUDE.md` |
| Per-project env sets (Keychain-stored variables injected into every terminal of a project, switchable per terminal; values linked to Passwords entries shared with the project; the set a run configuration starts with) | `Sources/OrchestratorCore/EnvSets/CLAUDE.md` |
| Local models (Claude Code agents on a model served on this Mac: the list and Settings ▸ Local Models, a model's folder and `start-server.sh`, one server per effort started and stopped by the app, the `orc-local-models` skill) | `Sources/Orchestrator/Views/Projects/CLAUDE.md` (Local models) |
| Grok agents (Grok Build in Team terminals), Grok profiles | `Sources/OrchestratorCore/GrokAgents/CLAUDE.md` |
| `watch_video` / `ask_grok` / `grok_image` / `grok_video` | `Sources/OrchestratorCore/{VideoWatch,AskGrok,GrokImage,GrokVideo}/CLAUDE.md` |
| Project icons (found in the repo), worktree icons (drawn by `claude -p`, cached 30 days, `usage.jsonl`) | `Sources/OrchestratorCore/WorktreeIcons/CLAUDE.md` |
| File viewer editor (`CodeEditor`: tree-sitter highlighting, soft wrap, Neon patches); the app's one diff view (`DiffView`, `FileDiff`); code navigation (⌘-click / ⌘B: imports and paths open the file, names list declarations + usages) | `Sources/OrchestratorSyntax/CLAUDE.md` |
| Find (⌘F) in the file viewer and diffs: editor, CSV table, JSON tree, Markdown page, PDF, diff (`TextMatcher`, `FindSession`, the bar, the key routing) | `Sources/OrchestratorSyntax/CLAUDE.md` (Find) + `Sources/Orchestrator/Views/Projects/FileTree/Preview/CLAUDE.md` |
| Completion in the file viewer's editor: language servers per worktree (TypeScript, Python, CSS / HTML / JSON, YAML, Bash, Dockerfile installed on demand; Swift, Rust, Go from the machine), the per-worktree index, the suggest list / details / snippets, the index status on each worktree | `Sources/OrchestratorCodeIntel/CLAUDE.md` + `Sources/OrchestratorSyntax/CLAUDE.md` (Completion) |
| Search Everywhere (⇧⇧: file names + text, reveal in tree, jump to line) | `Sources/Orchestrator/Views/Projects/SearchEverywhere/CLAUDE.md` |
| New Scratch File (⌥⌘N: language popup, scratches in App Support opened in the file viewer; Finder's Open With ▸ Orchestrator for the same languages) | `Sources/Orchestrator/Views/Projects/Scratches/CLAUDE.md` |
| File viewer: previews (images, SVG, PDF, Quick Look), audio + video players, CSV table (editable cells), JSON tree + formatter, ⌘-click links, Markdown/SVG/CSV/JSON view modes, soft wrap, live reload, a file's diff (Changes) | `Sources/Orchestrator/Views/Projects/FileTree/Preview/CLAUDE.md` |
| Terminal diff folding (Claude's edit diffs folded at display time, vendored SwiftTerm patches) | `Sources/OrchestratorCore/DiffFold/CLAUDE.md` |
| Terminal find (⌘F over any terminal's scrollback) | `Sources/OrchestratorCore/TerminalFind/CLAUDE.md` |
| Up next: prompts queued for an agent terminal, sent one per finished turn (panel under the terminal, ⌥⌘U, `queue_prompt` / `orc queue`, hold rules) | `Sources/OrchestratorCore/PromptQueue/CLAUDE.md` |
| The ribbon at the right of the Projects content pane (JetBrains-style icons: tool windows opening in one resizable panel: the agent's Issues, the project's Features, Knowledge, Project tree, Artifacts, System Prompt, Security, Databases, the Treemap) and the agent's Issues window: the issues an agent tracks in its conversation (new / discussed / in progress / done, `tracked_issue_*` MCP tools, per terminal, persisted) | `Sources/Orchestrator/Views/Projects/ToolWindows/CLAUDE.md` + `Sources/OrchestratorCore/TrackedIssues/CLAUDE.md` |
| Vanish Cam (Chrome extension on Google Meet: hold 🤙, 👍 or ✋ (or wave bye 👋) to dissolve out of your camera into your learned empty room and back; 🐟 fish swimming in front of and behind you; 🌊 the Sea Floor wallpaper live as your background; MediaPipe in an extension iframe, `getUserMedia` wrap, WebGL dissolve) | `extension/src/vanish/CLAUDE.md` |
| Photo Cam (Chrome extension, every site: stream a photo instead of your camera, picked per site from a 📷 pill, switchable mid-call; the real camera is off while the photo is on; `getUserMedia` wrap) | `extension/src/photocam/CLAUDE.md` |
| Actions Center dashboards fix (extension workaround for Google's blank Dashboards pages: answers a stuck Angular injector lookup with null; delete once Google's fix lands) | `extension/src/actionscenter/CLAUDE.md` |
| X drafts: posts, threads, articles (`x_*_draft` MCP tools, `xdrafts.sqlite`, extension composer fill) | `Sources/OrchestratorCore/XDrafts/CLAUDE.md` |
| Doctor (`doctor` MCP tool + Settings → Doctor: check catalogue, report shape, fix conventions) | `Sources/OrchestratorCore/Doctor/CLAUDE.md` |
| CVE Watch (Security tab, the Security tool window, `cve_*` MCP tools: CVE List / KEV / OSV feeds, lockfile + Docker + Nix inventory, field reports via Grok, auto fix agents, outdated dependencies from the package registries + Upgrade with agent) | `Sources/OrchestratorSecurity/CLAUDE.md` (+ `Outdated/CLAUDE.md`) |
| The Features, Knowledge and Project tree tool windows (the project docs: feature folders and knowledge base on the `project-docs` branch, one checkout at `<project>/project-docs` that every agent edits, auto-committed; set up / migrate gate, `DocsWebView` + `DocsMarkdownView` over `orc-docs://`, `docs_*` MCP tools; the Project tree: the project's pages by entry point from the profile's `tree` Node module, with the features that mention each) | `Sources/OrchestratorProjectDocs/CLAUDE.md` (spec, model, checkout, store, page server) + `Sources/Orchestrator/Views/Projects/Library/ProjectDocs/CLAUDE.md` (views) |
| Artifacts (pages an agent writes into the docs folder, each over its own SQLite database in App Support: named queries, migrations, `window.orc` in the page, `artifact_*` MCP tools, the Artifacts tool window, Open in Window) | `Sources/OrchestratorProjectDocs/CLAUDE.md` (Artifacts) + `Sources/Orchestrator/Views/Projects/ToolWindows/CLAUDE.md` (Artifacts) |
| The Databases tool window (per-project Postgres explorer, console, saved queries + agent Inbox, write approvals, Findings + captures, `db_*` MCP tools, the `orc-db` agent) | `Sources/OrchestratorDatabases/CLAUDE.md` |
| Passwords entry attachments: View in memory beside the entry (JSON tree + Format, CSV, Markdown, images, PDF, highlighted text), read-only until Edit, Save back into the vault | `Sources/Orchestrator/Views/Passwords/Attachments/CLAUDE.md` |
| Age encryption in Passwords (named key pairs + saved recipients synced with the iPhone, encrypt / decrypt files, view a decrypted file in memory; own age v1 implementation with post-quantum keys, interoperable with `age`) | `Sources/OrchestratorPasswordManager/Age/CLAUDE.md` |
| Welcome tour (first-launch slideshow: each feature with zoomed screenshots and an on / off switch, the tools the chosen features need, the optional voice model downloads) and Settings ▸ Features (`AppFeature`, `FeatureSettings`: what switching a feature off does) | `Sources/Orchestrator/Views/Welcome/CLAUDE.md` |
| The look: Liquid Glass chrome (toolbar items, glass sidebar, the bottom dock, glass controls), content sheets, light + dark, the no-glass-on-glass rules (`GlassChrome`, `AppShellTokens`) | `Sources/OrchestratorUI/CLAUDE.md` |
| Password manager | its `CONTEXT.md` + `docs/` |

When you add a feature, put its write-up in a `CLAUDE.md` beside its code and add one row here. Don't grow this file.

## Rules that apply everywhere

### No automated tests: a change is checked by using the app

No automated tests and no gates for this project. Don't write, change, fix or run tests (`Tests/`, `make gate`, `make test-fast`, `swift test`). Check a change only by using it directly in Orchestrator Lab (`make lab`, `docs/architecture/lab.md`; from an agent terminal, knowledge document `driving-lab-from-an-agent`), never in the daily driver. Compiling is fine. Report what you did in the Lab and what you saw; if something can't be shown there, say so.

### Persistence: never lose the user's state

`state.json` (in App Support) holds the project tree, but not scrollback or processes. Sessions rehydrate **paused**. Resume means a fresh shell in the persisted cwd.
- **Adding an optional field is additive.** It decodes against the current snapshot with a default and needs no schema bump.
- **Renaming, removing or restructuring a field needs a migration:** freeze the old shape (`PersistedSessionV<N>`), write `migrateVNtoVN+1`, bump `currentSchemaVersion`, and back up before applying.
- **Never delete backups programmatically.** They are the recovery path. In a past incident, a careless schema bump cost a user eight open projects.

Details: `docs/architecture/persistence-and-terminals.md`.

### Navigation state belongs to the place (hard rule)

Leaving a place and coming back must land exactly where you were. If you're in project A, worktree Y, agent AY2, then switch to project B and back, you're on AY2 in worktree Y of project A again. The same goes for anything else you navigate inside a place (the picked checkout, the open file, Tree/Changes, the split).
- **No global "current X" for anything scoped to a place.** Store it on the place (`RootProject.navigation`, persisted; `ProjectWorkspaceUI`, in-memory) and read the current place's copy (`AppState`'s accessors do this for the Projects tab).
- **Never reset or overwrite another place's state when switching.** Selecting something that's hidden by a filter or scope widens it rather than dropping the selection.

Details: `Sources/Orchestrator/Views/Projects/CLAUDE.md`.

### Agents sit on the right

In any screen that puts an agent beside other content, the agent's terminal is on the right: the content the user looks at or works on (files, a diff, a video) is on the left. Projects (files, then agents), Pull Requests and Video follow it; the Assistant keeps its agent in the middle, never on the left edge. A new screen with an agent does the same, and its hide / show button sits at the right end of its top row (`sidebar.right`).

### Terminal views are owned by the session

SwiftUI recreates `NSViewRepresentable`s freely. The session **permanently owns** its `TerminalHostView`, and `TerminalContainer`/`HostingView` (`Views/Projects/TerminalDetail.swift`) only reparent it. Never recreate the terminal view, or you kill the PTY and its scrollback. One terminal can have two containers (a PR reviewer or a video's agent in its own tab and in Projects): the shown one holds the view, and a hide waits for SwiftUI's update to end (hiding the first responder inside it hung the app).

### Render-cycle safety (each of these crashed in production)

- **Never mutate `@Published` state from a view body or any sync path reachable from `body`**: it triggers `_postWindowNeedsUpdateConstraints` during layout. `TerminalStore.selectedSession()` is render-reachable, so it defers resumes via `Task { @MainActor }`.
- **Never run subprocesses from `body` or from a `static let` initializer.** Lazies are `dispatch_once`, and spawning `Process` inside one can re-enter through the AppKit view graph and SIGTRAP ("trying to lock recursively"). Use an `NSLock`-guarded `nonisolated(unsafe)` cache and probe filesystem paths first. Cache subprocess-derived booleans on the model (e.g. `RootProject.isGitRepo`, refreshed by a detached `Task`).
- Views observing a session use `@ObservedObject`, so a deferred resume re-renders the detail.
- **No looping SwiftUI animation on anything that can stay on screen** (`.symbolEffect(…, options: .repeating)`, `.repeatForever`). It re-renders on main every frame and blocks on the render server; eight agent badges made keystrokes wait 400ms+. Loop in Core Animation instead (`CASymbol`, or a native `ProgressView` spinner, which animates in CA).
- **Text uses `.scaledFont(...)`, never `.font(...)`**, so it follows the app-wide text scale (View → Bigger/Smaller Text, ⇧⌘+ / ⇧⌘− / ⇧⌘0; `OrchestratorUI/TextScale.swift`). macOS ignores Dynamic Type. A `Font` parameter on a component is an `AppFont`.
- **Subprocesses finish through `terminationHandler`**, with output going to log files (`LoggedProcess`). No pipes + `waitUntilExit` on the main actor.
- **A hosting view's minimum comes from `MinimumSizeBoundary`, never from measuring its content**: the window root and each `NavigationSplitView` column (its own `NSHostingView`) are re-asked for their minimum on every constraints pass, and a `.frame(minWidth:)` or bare content answers by measuring everything under it (every tab layer, every scroll view's content). A scroll view of unbounded rows is a `LazyVStack` over a flat row array (a recursive row view isn't lazy). A hidden tab whose state lives at its root wraps its content in `WhileShown`. **Every tab fits 900pt**: the tabs share one ZStack, so one tab (even hidden) that can't get narrower lays out every tab wider than the window, clipped on the right; fixed-width panes and columns give way (`PaneFit`). Details: `Sources/OrchestratorCore/InputLag/CLAUDE.md`.
- **CoreAudio/AVAudioEngine calls never run on main** (HAL calls can wedge for more than 30s), and an audio tap never touches `@MainActor` state.

### One split view for all sidebar tabs ([ADR 0009](docs/adr/0009-sidebar-tabs-share-one-split-view.md))

Projects, Notes and Passwords share ONE `NavigationSplitView` (`ContentView.sidebarTabs`) with per-tab layers (`layer(_:)`). The window has one toolbar and one sidebar toggle, bound to the first split view mounted. A new sidebar tab is `AppTab.hasSidebar` + `sidebarWidth` + one `layer(.tab)` per column, **never its own split view**. Symptom of breaking this: the sidebar button sits outside the sidebar and toggles nothing. The ADR lists the fixes that don't work.

### Sheet hoisting

Never attach `.sheet` to a `List` row, `ForEach` element or `DisclosureGroup` content. Re-evaluation churns the modifier, and with an open menu AppKit flickers dismiss → present. Hoist the sheet to a stable parent and drive it with a `@Published` target on `AppState`. Working example: `AppState.worktreeSpawnTarget` / `worktreeCleanupTarget`, attached in `ProjectsDetail`.

### Small components, not megafiles

One concern per file, with a soft cap of about 1000 lines. A file crossing 1k LOC because of one change means you should decompose first. A helper stays with its owner until a second caller exists. `ContentView.swift` stays small: tab and window wiring only. Views live in `Sources/Orchestrator/Views/<Tab>/` (Projects has `Worktree/`, `FileTree/`, `SearchEverywhere/`, `ToolWindows/` (the ribbon), `Library/` (the folder keeps its old name: the views of the ribbon's project pages, each in its own folder: `Databases/`, `Security/`, `ProjectDocs/`), `Run/`, `BranchBar/`, `Treemap/`). A new sheet goes in `Views/<Tab>/<Feature>/<Feature>Sheet.swift`.

### Launching an agent goes through one chokepoint per engine

`ClaudeTerminal.launchCommand(...)` (`Session.swift`) builds every `claude` command line: `--agent/--model/--effort`, the prompt extension and the project's Claude profile (`env CLAUDE_CONFIG_DIR=…`). In-app spawns, PR reviewers and `orc adopt` all use it. `GrokTerminal.launchCommand(...)` is the same for `grok` (`GrokAgents/`). Don't build `claude …` / `grok …` strings anywhere else.

### One running instance

Per-project sockets are UUID-keyed against the shared `state.json`, and `Listener.start` unlinks before binding. A second instance would therefore steal sockets silently. `bootControlServerIfPossible()` probes the existing sockets first and stays offline on a hit. Never restart the running Orchestrator from an agent session, because you would kill your own host. Compiling is fine.

### Distribution

The sandbox must stay OFF: `forkpty` plus arbitrary child processes are incompatible with `com.apple.security.app-sandbox`.

## Agent skills

### Pull request review

`Sources/OrchestratorPullRequests` (`CONTEXT.md` there; spec `docs/specs/github-pr-review.md`). Reviews a project's GitHub PRs with an ordinary agent terminal.
- GitHub access is the user's `gh` login via `GitHubCLI` (binary probed at `~/bin`, Homebrew, Nix, then the login-shell PATH; never hardcoded). `GitHubRemote.parse` reads `origin` from `.git/config` (no subprocess, body-safe).
- `PullRequestStore` (one per app, `@EnvironmentObject`): PR lists per project, the user's `gh` login per project (`logins`, `gh api user` once per host; marks `PullRequestSummary.reviewRequested`), `ReviewRecord`s + `Finding`s in `<App Support>/pull-requests.sqlite` (`PullRequestDatabase`, schema v4: raw sqlite3, WAL, `schema_meta`, backup before migrate). git/gh run off-main; published state changes on main.
- `startReview`: `git fetch origin refs/pull/N/head:refs/pr/N` → worktree `<project>-worktrees/pr-N` on branch `pr/N-<sha7>` (`PullRequestGit`), the diff base pinned as `ReviewRecord.baseSHA` (merge-base of `gh`'s `baseRefOid`, fetched by SHA, and the head; every diff, the brief and `pr_context.base_sha` use it, so a merged or deleted base branch keeps the diff) → `mirrorLocalClaudeFiles` (project copies first, so an edited agent wins) then `ProjectInitializer.initialize` → `TerminalStore.addClaudeChild(ofRoot:inWorktree:…firstPrompt:startupCommandPrefix:)` (the Node install as the prefix) with the bundled `orc-pr-reviewer` agent (Claude Code or Grok Build) and `PullRequestBrief.firstPass` as the first prompt. How to review is the `pr_review_instructions` MCP tool (`ReviewInstructions`): `<App Support>/pr-review/instructions.md` (every project; written from `ReviewInstructions.defaultText` on first read) plus `pr-review/projects/<project id>.md` (that project's extra, appended under "This project" and winning on conflict), read fresh on every call, so an edit reaches every project with no release or restart; edited in Settings → Pull Requests (`PullRequestSettings`) or directly. **To change how reviews are done, edit those files, not `defaultText`.** Every settled version is kept in `pr-review/backups/` (never deleted; `ReviewInstructionsTests`). The agent body and the brief only point at the tool and carry the app's contract.
- The reviewer files findings through the `pr_*` MCP tools (`PullRequestControlHandlers`, resolved by the caller's `session_id`); its end-of-pass report is ONE channel `result` to the project's virtual inbox `pr-review:<8hex>` (`PullRequestAddress`, registered by `attachControlPlane`) whose first line is `VERDICT: approve|comment|request_changes` (`PullRequestReport.parse` → `suggestedVerdict` + `firstPassFinishedAt`; the lines under it are a note to the operator, never posted; `firstPassStartedAt` is when the current brief was typed). Findings filed before that report are `.reviewer`, after it `.discussion`.
- **The reviewer runs and edits the PR in its worktree.** The spawn chains the project's Node install (`Worktrees.detectNodePackageManager`, as for agent worktrees) before the agent boots; the brief and the instructions let it build, test, run the app and edit files to check a finding; it commits only its proof tests (one per finding, test files only) and never pushes or writes to GitHub. Every diff is `baseSHA...headSHA` (the PR head, not the worktree's HEAD), so those commits never enter the review. A blocking / should-fix behaviour finding is proven before it is filed: a repo-framework test with a quoted oracle (PR description, existing test, doc, contract), red on the head on an assertion, the same test green on the base or with the reviewer's fix; unreproducible ones are dropped or titled `Unproven:`.
- Start again on a `.detached` review of the same head reuses the record (findings kept, worktree re-checked out only if gone); a moved head is a new review. A paused reviewer (app relaunch) resumes in place via `resumeReviewer` / `TerminalStore.resumeIfPaused`, never through the Projects selection; a first pass that never reported is re-armed on resume (brief typed again, report awaited).
- Posting is one `gh api POST pulls/N/reviews` (`ReviewPostPayload`): verdict → event (on the user's own PR always `COMMENT`: GitHub refuses its author an approval or change request; `ReviewVerdict.postable`, `isOwnPullRequest`, `testYourOwnPullRequestPostsAsAComment`), summary → body (written then by `ReviewSummaryWriter`, one `claude -p --model sonnet` over the included findings: what the author is asked to change, never what the PR does; plain-list fallback; the operator's own summary wins and skips it), included findings anchored in a changed file → `comments[]` (RIGHT side), the rest under "Outside the diff" in the body; a 422 on an anchor (`GitHubCLI.isAnchorRejection`, read from GitHub's reason, which `gh api` failures now carry from the JSON reply) retries with everything folded into the body; any other refusal is shown as it is. Right before posting, the reviewer's test commits (`headSHA..HEAD`) are pushed to the PR's branch (`ReviewTestPush.decide`: test files only (`TestPaths`), never forced, refused when the branch moved or a fork disallows maintainer edits) and linked from the body with the author's exact steps (pull or `git am` them, run each commit's `Run:` command, fix the code not the tests, commit and push); when they can't go, the body carries them as a `git am` patch (`ReviewTestPushTests`, `testReviewerTestCommitsStayOutOfTheDiffAndPush`). `discardReview` closes the terminal, removes worktree, branch and `refs/pr/N`, and deletes the findings (a posted review keeps them); a successful post runs it too, so the reviewer and its worktree go once the review is out (posted diffs then read from the project repo).

### Domain docs

Multi-context: `CONTEXT-MAP.md` points at the root `CONTEXT.md` and per-context `Sources/<Target>/CONTEXT.md`; ADRs in `docs/adr/`. See `docs/agents/domain.md`.
