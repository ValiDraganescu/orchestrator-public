# Doctor

One pass over everything the app leans on (CLIs, on-device models, keychain secrets, services, permissions), one `DoctorReport` with two consumers: the `doctor` MCP tool (`ControlServer` → `doctorHandler` in `OrchestratorApp`, encoded snake_case + ISO-8601) and Settings → Doctor (`Views/Settings/DoctorSettings.swift`).

## Shape

- `DoctorRegistry.shared` (actor): `register`, `run(only: feature)`, `run(ids:)` (a few checks by id, not cached: the welcome tour), `cached`. `run` executes every check concurrently in a task group, sorts results back into registration order, caches the report.
- `DoctorCheck(id:group:name:neededBy:run:)` with a `DoctorCheckBuilder` (`ok` / `attention` / `missing` / `off`) so a check never repeats its identity. `group` is a `DoctorGroup` (five groups, raw value = the header text; `.security` is filled from `OrchestratorSecurity`, not from the Core catalogue). `neededBy` is the feature id list `run(only:)` filters on (`pull-requests`, `agents`, `dictation`, …).
- `DoctorReport.build` → `ok` (no `missing`), `summary{ok,attention,missing,off}`, `message` (the one line an agent relays: all-good with counts, else "N missing: name (impact); …" + "N need attention: names"), `checks[]`, `ranAt`, `durationMs`. `DoctorReportMarkdown` renders the same report as a Markdown table per group ("Copy report").
- Statuses: `ok`; `attention` = works but degraded or about to break; `missing` = needed and absent; `off` = optional and not configured (never counts against `ok`).

## Catalogue (`DoctorChecks.all(host:)`)

| File | Ids |
|---|---|
| `DoctorCLIChecks` | `cli.git`, `cli.gh` (auth status → account, scopes, protocol), `cli.claude` (`claude auth status --json` on the master config), `cli.grok` (`off` when absent, `auth.json` login), `cli.node` (nvm's node on the login PATH or `~/.nvm/alias/default`, then pnpm/yarn/bun/npm), `cli.helpers` (the app's own ffmpeg, ffprobe and uv in `Contents/Helpers/bin`, `BundledHelpers`; missing only in a build without them). There is no jq check: the Bash denylist hook needs only macOS's `plutil` since 2026-12-18 |
| `DoctorModelChecks` | `models.parakeet-tdt`, `models.parakeet-eou`, `models.kokoro` (folders + size under `~/Library/Application Support/FluidAudio/Models/`, FluidAudio's `folderName`s; Kokoro's under `~/.cache/fluidaudio/Models/`, where FluidAudio keeps its voices), `models.apple-intelligence` (`off` unless `TranscriptCleaner.isEnabled`) |
| `DoctorIntegrationChecks` | `integrations.bridge` (token + live status from `DoctorHost`), `integrations.browser-extension` (native host manifests) |
| `DoctorSystemChecks` | `system.microphone` (`authorizationStatus`, no prompt), `system.accessibility` (`AXIsProcessTrusted`), `system.local-https` (`~/.local/dev-certs`, Caddyfile/nginx.conf, `pgrep`), `system.code-signing` (leaf certificate of `Bundle.main`: Apple Development ok, "Orchestrator Dev" / ad-hoc attention), `system.control-socket` (`MCPStatusProbe.probe` round trip) |

| `SecurityDoctorChecks` (`Sources/OrchestratorSecurity/`, group `CVE Watch`, `neededBy: cve-watch`; registered by `OrchestratorApp` through `SecurityWiring.doctorChecks()`) | `security.cve-feed` (`feed_state.cveList` more than 30 min past `next_due_at`, or never synced), `security.kev-feed` (last ok older than 26 h), `security.osv` (the last OSV error with no later success), `security.lockfiles` (an injected provider of unreadable lockfiles per project; the store fills it), `security.grok` (`GrokBinary.resolve()`; `off` → field reports off), `security.field-report-budget` (today's `field_report_costs` against the daily budget) |

`DoctorHost` carries what only the app knows (open projects' socket paths, bridge state + APNs fan-out); `OrchestratorApp.registerDoctorChecks()` fills it at boot. Tests and `orc` use `DoctorHost()`.

## Rules

- A check is cheap: filesystem probes, `--version`, a keychain read, one request. Subprocesses go through `DoctorProbe.run` (`LoggedProcess`, log under `<logs>/doctor/`, 8s local / 3s network budget). Binaries resolve with `DoctorProbe.resolve` (well-known dirs, then the login-shell PATH), never `which` in a shell, never from a `static let` initializer.
- Never prompt: no `requestAccess`, no `AXIsProcessTrustedWithOptions(prompt)`, no keychain writes.
- Fix strings follow `DoctorFix`: `Settings → <Tab>` (the pane opens the tab), a URL (`https://…`, `x-apple.systempreferences:…`; the pane opens it), else a command the pane copies to the clipboard. The pane never runs an installer. Never suggest brew; this machine uses nix.
- Adding a dependency means adding a check here (and its `neededBy` feature id) so the doctor can name it.

Tests: `DoctorTests` (report building, message wording, `run(only:)`, markdown, parsers against fixtures). `ORC_DOCTOR_LIVE=1 swift test --filter DoctorLiveTests` runs the real catalogue and prints the report.
