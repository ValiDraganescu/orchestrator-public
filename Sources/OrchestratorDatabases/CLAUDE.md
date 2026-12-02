# Library ▸ Databases (Postgres explorer)

A per-project Postgres explorer in the project's Library shelf, plus a dedicated DB agent (graduated from the Lab on 2026-10-23). Design: https://claude.ai/artifact/VFSbXCwrKRi2htePF6DwzZ (screens 1–6 + the DB agent note).

## Rules (the product decisions)

- **Per project only.** Connections belong to one `RootProject`; there is no app-wide list.
- **Writes always ask.** A connection is `readOnly` (the server refuses writes: every session runs `SET default_transaction_read_only = on`) or `askEachTime` (each write is dry-run in a rolled-back transaction, then waits for approval). There is no "always allow".
- **Prod: agents only read.** An agent never executes a write on a `prod` connection; its change goes to the project's **Inbox** as SQL the operator runs by hand. On local / staging with `agentAccess == .readWrite`, `db_execute` dry-runs and waits for the operator's approval (`WriteApproval`). `DatabaseConnection.agentsMayExecuteWrites` is the one predicate.
- **Agents add connections, the operator authenticates them.** `db_connection_add` stores a connection (host, port, database, user, environment, SSL, SSH tunnel with a key *path*) with `awaitingAuthentication` = the calling chat and `passwordSource = .none`. Credentials in the arguments (`password`, `url`, `database_url`, …, a key's text) are refused, write policy and agent access are the environment's defaults, and nothing connects through it (`DatabaseExplorerStore.session` throws, every `db_*` call refuses) until the operator saves it from the connection sheet, which clears the field.
- **Any chat can propose.** `db_saved_save` / `db_inbox_add` work from every Orchestrator session in any project: they take a target project (+ connection) and land in that project's Inbox / saved queries with the chat's name (`AgentOrigin`). They never run anything.
- **Findings only find.** They describe (evidence, where to look, SQL to re-check) and copy cleanly (Markdown, issue, agent prompt, one line). Fixing is someone else's job.
- **The UI keeps only what the operator looks at or runs**: tree, console, results, read-only table browse, saved queries + Inbox, connection sheet, write approval, Findings. Plans, schema diffs, ER diagrams, seeding from prod's shape and capture setup are the DB agent's (`db_*` tools).

## Layout

| Path | Holds |
|---|---|
| `Model/` | `DatabaseConnection` (+ env, write policy, agent access, SSL, tunnel, password source), `QueryRun` / `StatementResult` / errors, `SchemaSnapshot`, `SavedQuery` / presets / versions, `InboxItem` / `WriteApproval` / `DryRunSummary`, `DatabaseFinding` / `Capture` / `CaptureReading` |
| `SQL/SQLScript` | statement split, read/write classification, `:name` / `$n` parameters (quote-, dollar-body- and comment-aware) |
| `Engine/` | `DatabaseSession` / `DatabaseConnector` protocols, `PostgresConnector` (wire client on SwiftNIO + NIOSSL), `SchemaIntrospector` |
| `Credentials/` | `DatabasePasswords` (Keychain item per connection, env set variable incl. a `DATABASE_URL`, `~/.pgpass`) |
| `Store/` | `DatabasesRepository` (`<App Support>/databases.sqlite`, JSON docs, schema v1), `DatabaseExplorerStore` (+ feature extensions), `DatabaseWorkspace` (per-project in-memory navigation) |
| `SavedQueries/` | `.orchestrator/queries/**/*.sql` files with a `-- @key value` header |
| `Agent/` | `DatabaseControlHandlers` (the `db_*` socket commands), `DatabaseShape` (`db_shape`), `SQLBinding` |
| `Findings/` | captures (readings of `pg_stat_statements` + table/index stats), analyzers, structural checks, `FindingFormatter` |

App side: `Sources/Orchestrator/Databases/DatabaseWiring.swift` (store ↔ `TerminalStore`, handler install), views in `Sources/Orchestrator/Views/Projects/Library/Databases/`. MCP surface: `Sources/orc/DatabaseTools.swift`. Agent: `Resources/default-subagents/orc-db.md` (Core).

The UI (tree, console + write guard, results grid, table browse, saved queries + Inbox, connection and approval sheets, Findings; its state and helpers): `Sources/Orchestrator/Views/Projects/Library/Databases/CLAUDE.md`.

## Engine

- Our own Postgres client on SwiftNIO: **simple query protocol** (text results for every type, multi-statement scripts, NOTICEs, command tags). PostgresNIO was rejected: binary results only, no multi-statement scripts.
  - `Engine/Wire/`: `FrontendMessage` (encoding), `BackendMessage` (framing + decoding; DataRows are decoded only when kept), `PasswordAuth` (MD5, `SCRAMClient`: SCRAM-SHA-256 without channel binding, server signature verified), `WireChannel` (NIO `ClientBootstrap` on `MultiThreadedEventLoopGroup.singleton`, inbound bytes → an `AsyncThrowingStream`, read in order; TLS added at the front of the pipeline after the server's `S`).
  - `PostgresConnector`: tunnel → TCP → SSLRequest unless `disable` (`S` → NIOSSL: prefer/require no verification, verify-ca CA only, verify-full CA + host, system roots; `N` → only `prefer` goes on in plain text; bytes behind the `S` are refused) → startup (3.0, `application_name=Orchestrator`, UTF8) → trust / cleartext / MD5 / SCRAM → `SHOW server_version_num` (+ `SET default_transaction_read_only = on` when `readOnly`). A startup ErrorResponse (wrong password, unknown db) throws the server's `DatabaseServerError`.
  - `PostgresSession` (actor): one FIFO gate, so statements run strictly one at a time (actors are reentrant; the gate isn't). `cancel()` never waits for it: a side connection sends CancelRequest (pid + key) to the address connected to (the tunnel's local end with a tunnel), the statement fails with 57014. A dropped socket sets `isClosed` at once (FATAL text kept when the server sent one). Column `typeName`s come from a built-in table, then one `pg_type` lookup per unseen OID per session (best effort). A domain column / parameter is described by its base type (Postgres's choice). COPY TO STDOUT → a one-column `copy` result; COPY FROM STDIN → CopyFail + a clear error.
- `DatabaseSession.exclusive { session in … }` holds the gate across several `run`s (a default implementation exists for fakes). Dry runs and prepared statements use it, so another caller's statement can never land inside their transaction. (`executeReadOnly`'s `BEGIN … ROLLBACK` is three separate runs and should move onto it.)
- Two sessions per connection (`SessionRole.console` / `.background`) so a long console query never blocks an agent read, a capture reading or a schema refresh.
- **Prepared statements** (`+Execution`, `ParameterizedRun`): saved query parameters (`:name`, `$n`) are numbered per statement (`SQLScript.numbered`; a script runs statement by statement inside one `exclusive`, `ParameterizedRun.script`, statements without parameters as they are, a failure's partial run holding the earlier results), typed by the server (`PREPARE orc_probe_… ; SELECT format_type(…) FROM pg_prepared_statements …; DEALLOCATE` in one round trip) and run as `PREPARE orc_<sha256 of the numbered statement>(types) AS …` once per session (names tracked per session object, weakly; 42P05 tolerated; 26000 → prepared again) + `EXECUTE orc_<hash>(literals)` with `SQLLiteral.quote`d values (NULL for nil or missing). `sentText` is the exact text sent. Every console run goes to `console_history` (last command tag, `error: …` or `cancelled`).
- Reads for agents and captures go through `DatabaseExplorerStore.executeReadOnly` (`BEGIN TRANSACTION READ ONLY … ROLLBACK`): the server enforces it whatever the classifier thinks.
- Dry run of a write: `BEGIN`, script, `ROLLBACK` always, inside `exclusive` on the background session. A script wrapped in its own `BEGIN` / `START TRANSACTION` … `COMMIT` / `END` is dry-run without them (`DryRun.unwrapped`); any other transaction control (COMMIT mid-script, ROLLBACK, SAVEPOINT, PREPARE TRANSACTION, …) is refused before anything runs. A lone UPDATE / DELETE without RETURNING first runs as `… RETURNING *` (5 rows kept) behind a savepoint that is rolled back, for `sample`.
- `SchemaIntrospector`: one round trip, eight catalog queries (schemas, relations, columns, PK/FK constraints, indexes, functions, sequences, enum/domain/composite/range types), joined in Swift. Partitions and extension members are left out. Postgres 11+. 300 tables in well under a second.
- SSH tunnel (`SSHTunnelProcess`): `/usr/bin/ssh -N -L 127.0.0.1:<free port>:<db host>:<db port> -o ExitOnForwardFailure=yes -o BatchMode=yes [-p] [-i] [user@]host`, output to `<App Support>/logs/db-tunnel-<id>.log`, ready when the local port accepts (15 s max; ssh exiting first is the error, with its last log lines), stopped on close. TLS through a tunnel verifies against the real db host.

## Agent

- **`db_*` commands** (`Agent/DatabaseControlHandlers` + `+Proposals` + `DatabaseShape`): one table of commands behind `ControlServer.databaseHandlers` (`DatabaseControlHandlers.make(store:hooks:extra:)`; `extra` = another area's commands, e.g. findings, through the same closure). `DatabaseHandlerHooks` is what only the app knows (caller terminal name / cwd, project by name or id, project names), filled in `DatabaseWiring.makeHandlers`. JSON results, snake_case, never a password.
  - Read: `db_connections` (+ `you_may`, the rule in words), `db_schema` (compact list, or one table with `referenced_by`), `db_query` (refused when `SQLScript.isReadOnly` says it writes; rows default 200, max 2000), `db_explain` (FORMAT TEXT; `analyze` → + BUFFERS, read-only statements only; parameters → `GENERIC_PLAN` on PG16+), `db_saved_run` (read-only saved queries only, values bound as literals by `SQLBinding`), `db_shape` (pg_stats + reltuples + FK fan-out; values of columns that aren't enum / bool / numeric masked to lengths, histograms also kept for dates / times). Every read goes through `executeReadOnly` on the background session.
  - Write: `db_execute` → refused on prod (towards `db_inbox_add`) and wherever `agentsMayExecuteWrites` is false; else `requestApproval` (15 min) and the outcome / denial + note.
  - Add: `db_connection_add` (`Agent/DatabaseControlHandlers+Connections`, takes `project`): see Rules; `db_connections` shows `awaiting_authentication` + `added_by`, and `you_may` says nothing yet.
  - Propose (never run): `db_console_insert` (new console tab in the caller project's `DatabaseWorkspace`), `db_inbox_add`, `db_saved_list/get/save/delete` — the last five take `project` (name or id, default the caller's). `AgentOrigin.projectName` is set only when the chat runs in another project.
  - `agentAccess == .off` refuses every command that names (or defaults to) that connection.
- **Approvals** (`+AgentWork`): dry run (a throw = `.failed` at once, the operator is never asked about a server that can't be reached) → `pendingApprovals` + repository → the call suspends (`ApprovalWaiters`, keyed by approval id) until `decide` or the timeout (`.expired`). Approved → `BEGIN`, the statements one `run` each, `COMMIT` (`ROLLBACK` on error → `.failed`) inside `exclusive` on the background session, outcome `UPDATE 3 · 12 ms`, a console-history row. A script's own `BEGIN … COMMIT` is unwrapped into ours; a script with other transaction control runs as written (`ApprovedScript.ownsTransaction`), a failure rolling back whatever is open. Progress is `approvalRuns` (in memory, per project: `ApprovalRun` with statement N of M, the current one's first line, started / finished, phase running / cancelling / finished) until the operator closes it (`dismissApprovalRun`); `cancelApprovalRun` sends the session's CancelRequest (57014 → "Cancelled after 12s; rolled back…"). Every state change is persisted.
- **Inbox**: `addInboxItem` / `setInboxStatus` (only `.open` items stay published) / `keepInboxItem` (→ saved query, folder default `Inbox`, author = the item's chat).
- **Saved query files** (`SavedQueries/SavedQueryFile`): `<root>/.orchestrator/queries/<folder-slug>/<name-slug>.sql`, header `-- @name`, `@folder`, `@description` (one line each), `@connection`, `@param <name> <type>`, `@author you | agent <name> (<project>)`, `@updated <iso8601>`, blank line, SQL. Parsing is tolerant (any case / spacing, unknown keys ignored, `[project]` accepted, missing name / folder from the path, no header = all SQL); parameters always come from the SQL. `writeQuery` keeps the previous text as a version (also on delete, rename and restore), moves the file when name / folder change, and carries presets along. `reloadSavedQueries` re-reads the folder.
- **The DB agent**: `Resources/default-subagents/orc-db.md` (seeded like every default subagent). `DatabaseWiring.startDBAgent(root:terminals:message:)` finds the open `orc-db` terminal or starts a Claude child of the root named "DB agent" (never selecting it: it shows in the Databases page's side panel, `DatabaseWorkspace.agentPanelOpen`); the UI calls it through `store.openDBAgent(projectID)` / `store.sendToDBAgent(projectID, text)` (a new agent gets the text as its first prompt, an open one as a channel `task` from `operator` via `deliverFromApp`).
- MCP: `Sources/orc/DatabaseTools.swift` (catalog + a relay forwarding the args as they are plus `session_id`).

## Persistence

`databases.sqlite` (rows scoped by project id): connections, query presets, query versions (every change of a saved query file, never pruned), Inbox, approvals (pending ones from a previous run become `expired` at launch), captures + readings, findings, console history. Passwords never: Keychain service `com.orchestrator.database-password`, account = connection id. Navigation inside the Databases item is per project (`DatabaseWorkspace`, in-memory); the Library selection itself is `ProjectSelection.databases`, persisted with the project.

## Findings + captures (`Findings/`, `Store/DatabaseExplorerStore+Captures.swift`)

Postgres keeps running counters; a **capture** reads them at the start, hourly while the app runs and at `endsAt`, and the differences are what ran in the window. A reading (`ReadingQueries`) is four small reads through `executeReadOnly` on the background session: server (`pg_postmaster_start_time()`, + `pg_stat_statements_info.dealloc` / `stats_reset` on PG14+), `pg_stat_statements` of this database (`total_exec_time` PG13+ vs `total_time`, `shared_blk_read_time` PG17+ vs `blk_read_time`, `AND toplevel` PG14+), `pg_stat_user_tables`, `pg_stat_user_indexes` + sizes. Each query text is stored once per capture (`compactTexts`). Every read of one connection goes through `CaptureRunner.serialized`, so readings, samples and EXPLAINs never interleave on the shared session.

- **Readiness** (`ServerProfile` → `Readiness.checks`): pg_stat_statements (version, slots used of `.max`), primary vs replica, whether the role reads every query's text (superuser / `pg_read_all_stats`), PG16+ for generic plans, stats reset age, `track_io_timing`. Only an unreadable server or an already-running capture is `blocking`; the rest are warnings with a polite, exact `request` (the setting, the SQL, whether it needs a restart).
- **Modes**: `statements` (pg_stat_statements deltas) or `sampling` when the view can't be read (`ActivitySampler`: `pg_stat_activity` once a second, keyed by `query_id` or a hash of the literal-free text, calls = executions seen, time = samples × 1 s). Sampling findings say `partial (sampled)` in their summary, and the app must stay awake.
- **Schedule** (`CaptureRunner` + `CaptureSchedule`): one loop per capture, waking at least once a minute; hourly slots count from the start, a slot passed without a reading (sleep, app not running) is `missedReadings` and the next reading covers it; a failed reading retries after 5 min. `resumeCaptures()` (called by the app at launch) restarts every `running` capture from the repository; an overdue one finishes at once. `repeatsWeekly` (an optional `Capture` field): when it finishes, the next one is created `running` with no readings (`isScheduled`) a week after its start. `stopCapture(analyze: true)` = final reading + findings now; `analyze: false` = cancelled, the series ends.
- **Deltas** (`CaptureDeltas`): a restart (`serverStartedAt` moved), a stats reset (`stats_reset` moved, or any counter that went down) or an evicted + re-added shape counts its later value whole; nothing is ever negative. `restarted` / `statsReset` / `evicted` (dealloc growth, else shapes that vanished) are flagged in `CaptureSummary`. `hourly` spreads each pair of readings over the hours it overlaps; an hour no pair reached is nil.
- **Analysis** after every hourly reading (findings update while capturing, nothing marked gone) and at the end. Plans: the 10 hottest shapes (≥ 1% of time) are explained with `EXPLAIN (GENERIC_PLAN, VERBOSE, FORMAT JSON)` (PG16+, shapes with `$n`) or plain `EXPLAIN`, never ANALYZE, 5 s timeout. `PlanReader.explainable` turns pg_stat_statements' `interval $1` (a normalized typed literal) back into `$1::interval`.

### Analyzers (only describe)

Each finding: title, summary line, 3–4 stats, evidence (what was seen, with numbers), direction (where to look; never "run CREATE INDEX"), a read-only `checkSQL`, `seenOn` (`ServerProfile.seenOnLabel`: `prod primary`, `staging replica`, `local`). Ids are stable fingerprints (never a query id where a table + columns can name it), severities:

| Id | From | Severity |
|---|---|---|
| `queries/seq-scan/<schema.table>/<cols>` | plan seq scan of a table ≥ 10k rows, shapes merged per table + filter columns | share of DB time ≥ 20% high, ≥ 5% medium, else low (kept at ≥ 1% or ≥ 1k calls/day) |
| `queries/hot/<queryid>` | a shape ≥ 25% of DB time no seq-scan finding covers | ≥ 50% medium, else low |
| `queries/function-wrapped/<schema.table>/<fn>(<col>)` | `lower(col) = …` etc. in WHERE, no expression index | ≥ 5% or ≥ 10k calls/day medium, else low |
| `queries/leading-wildcard/<schema.table>/<col>` | `LIKE '%…'` or a concatenated pattern (`$1 \|\| $2`), no trigram index | ≥ 5% on a big table medium, else low |
| `indexes/unused/<schema.index>` | 0 scans over ≥ 20 h, primary only (never from a replica alone), not unique / PK / constraint | ≥ 10 MB medium, else low |
| `indexes/duplicate/<schema.index>` | same definition (medium) or a leading btree prefix (low) | |
| `indexes/missing-fk/<schema.table>(<cols>)` | FK columns lead no index, table ≥ 1k rows | ≥ 1M rows medium, else low |
| `bloat/<schema.table>` | dead ≥ 20% and ≥ 10k (evidence: last autovacuum, oldest open transaction) | ≥ 50% high, ≥ 30% medium, else low |
| `stats/stale/<schema.table>` | rows changed since ANALYZE ≥ 20% of live and ≥ 10k | info; low once ≥ 100% |
| `readiness/*` | pg_stat_statements off, `<insufficient privilege>` texts, slots ≥ 90% / evictions, track_io_timing off, replica | info / low |

`runStructuralChecks` / `structuralFindings` need no capture (duplicate + missing-FK indexes, bloat, stale stats, readiness) and may only mark those prefixes gone (`FindingsAnalysis.structuralPrefixes`). `FindingsLedger.merge`: first-seen and set-aside survive; `isNew` = not seen before in the previous finished capture of the connection (a first capture marks nothing new); a final analysis marks what it didn't produce `.gone`; `seenOn` joins the same id open on the project's other connections.

### Copy formats (`FindingFormatter`, `DatabaseExplorerStore.format` / `formatAll`)

Markdown (`### [Sev] title`, `**Database:** name (seen on)`, finding id, stat bullets, **What we saw.**, **Where to look.**, a `sql` block), Issue (`Title: [db] …` + the body + the footer asking to re-run the SQL), Agent prompt ("Confirm it first with the SQL, then propose a migration; do not run it." + Markdown), One line. Golden strings in `FindingFormatterTests`.

### Agent surface

`Agent/DatabaseFindingsCommands.swift` (`db_findings {connection?, format?, include_closed?, refresh?}`, `db_capture_start {connection, hours, repeat_weekly?}`, `db_capture_status {connection?}`; only connections with `agentsMayRead`), glued into the `db_*` handler; MCP descriptions in `Sources/orc/DatabaseFindingsTools.swift`.

### Tests

`Tests/OrchestratorDatabasesTests/Findings/`: delta math (restart, reset, eviction, missed hours), every analyzer on synthetic readings, fingerprint stability, ledger (new / gone / aside / seen on), formatter goldens, the capture lifecycle over a fake server (`CaptureLifecycleTests`: hourly → final → weekly repeat, resume after relaunch, sampling), and `LiveCaptureTests` (a table, traffic, a capture → the seq-scan finding) through a test-only `psql` session, skipped unless `DBX_TEST_PORT`.

## Tests

`Tests/OrchestratorDatabasesTests`. Live tests (`PostgresLiveTests`) run against the throwaway server from `scripts/dbx-test-postgres.sh start` (Postgres 17 from nixpkgs on 127.0.0.1:55432, or `DBX_TEST_PORT=… scripts/dbx-test-postgres.sh start` for another port, e.g. a second worktree; TCP only, no Unix socket; db `dbx_test`, users `postgres` trust, `scramuser` / `scram-secret`, `md5user` / `md5-secret`, TLS on with a self-signed certificate, `pg_stat_statements` preloaded) and are skipped unless `DBX_TEST_PORT` is set (`eval "$(scripts/dbx-test-postgres.sh env)"`). Their fixtures live in the `dbx_engine` schema. Never point tests at any other server. `WireProtocolTests` are pure: message encoding/decoding, MD5, SCRAM (RFC 7677 vector), tunnel arguments, dry-run guards.
