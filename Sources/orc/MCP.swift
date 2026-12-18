import Darwin
import Foundation
import MCP
import OrchestratorShared

/// MCP stdio server backed by the official Swift SDK.
/// Forwards tool calls to the Orchestrator app via its control socket.
final class PendingRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: (OrchestratorShared.Response) -> Void] = [:]

    func register(_ id: String, _ handler: @escaping (OrchestratorShared.Response) -> Void) {
        lock.lock(); defer { lock.unlock() }
        map[id] = handler
    }

    func take(_ id: String) -> ((OrchestratorShared.Response) -> Void)? {
        lock.lock(); defer { lock.unlock() }
        return map.removeValue(forKey: id)
    }

    func drop(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        map.removeValue(forKey: id)
    }
}

actor MCPServer {
    private nonisolated let client: Client
    let sessionID: UUID
    private let pending = PendingRequests()
    private let server: MCP.Server

    init(client: Client, sessionID: UUID) {
        self.client = client
        self.sessionID = sessionID
        self.server = MCP.Server(
            name: "orchestrator",
            version: "0.1.0",
            instructions: engineAdjustedInstructions(skillInstructions(sessionID: sessionID)),
            capabilities: .init(
                tools: .init(listChanged: false)
            )
        )
    }

    func run() async throws {
        // One thread reads the socket, demuxing responses (by id) and events.
        Thread.detachNewThread { [weak self] in self?.socketReadLoop() }

        // Subscribe to our own inbox so channel events flow through.
        // `channels`: whether our Claude would act on a push at all.
        do {
            try client.send(OrchestratorShared.Request(id: UUID().uuidString, cmd: "subscribe",
                                    args: ["session_id": AnyCodable(sessionID.uuidString),
                                           "channels": AnyCodable(HostChannels.enabled())]))
        } catch {
            MCPTrace.log("subscribe send failed: \(error)")
        }

        // Auto-handshake: when this Claude was spawned by another Claude (the
        // spawn flow sets ORCHESTRATOR_PARENT_SESSION_ID in the child shell),
        // notify the parent that we're ready to receive tasks. The parent gets
        // it as a `notifications/claude/channel` push, no polling needed.
        let parentEnv = ProcessInfo.processInfo.environment["ORCHESTRATOR_PARENT_SESSION_ID"] ?? ""
        if let parentID = UUID(uuidString: parentEnv) {
            do {
                try client.send(OrchestratorShared.Request(id: UUID().uuidString, cmd: "send_message",
                                        args: [
                                            "from": AnyCodable(sessionID.uuidString),
                                            "to": AnyCodable(parentID.uuidString),
                                            "type": AnyCodable("status"),
                                            "content": AnyCodable("ready"),
                                        ]))
            } catch {
                MCPTrace.log("ready handshake send failed: \(error)")
            }
        }

        await registerHandlers()

        let transport = StdioTransport()
        try await server.start(transport: transport)
        // server.start() internally re-registers the SDK's default handlers
        // (including the default `initialize`), overwriting whatever we set in
        // registerHandlers(). Re-register the channel-aware handlers AFTER
        // start() so ours win at request-dispatch time. The SDK's read loop
        // runs in a background Task; this small window before
        // waitUntilCompleted() is enough for our overrides to take effect
        // before the client's initial `initialize` request is dispatched.
        await registerChannelOverrides()
        await server.waitUntilCompleted()
    }

    // MARK: - Handler registration

    /// Registers the channel-aware `initialize` handler that declares the
    /// `experimental.claude/channel` capability. The Swift SDK's
    /// `Server.Capabilities` is a fixed Codable struct with no `experimental`
    /// field, so we route `"initialize"` to a custom Method whose Result
    /// mirrors the spec but includes `experimental`. Without this, Claude Code
    /// never registers a `notifications/claude/channel` listener for this
    /// server and our handshake / channel pushes are dropped silently.
    ///
    /// Called AFTER `server.start()` because the SDK re-registers all default
    /// handlers (including the default `initialize`) inside `start()`,
    /// overwriting anything we set up earlier in `registerHandlers`.
    private func registerChannelOverrides() async {
        let serverName = "orchestrator"
        let serverVersion = "0.1.0"
        let instructions = skillInstructions(sessionID: sessionID)
        await server.withMethodHandler(ChannelInitialize.self) { params in
            return ChannelInitialize.Result(
                protocolVersion: params.protocolVersion,
                capabilities: ChannelInitialize.Capabilities(
                    experimental: ["claude/channel": [:]],
                    prompts: nil,
                    tools: ChannelInitialize.ListChanged(listChanged: false)
                ),
                serverInfo: ChannelInitialize.ServerInfo(name: serverName, version: serverVersion),
                instructions: instructions
            )
        }
    }

    private func registerHandlers() async {
        await server.withMethodHandler(ListTools.self) { _ in
            .init(tools: Self.toolsCatalog())
        }

        await server.withMethodHandler(CallTool.self) { [weak self] params in
            guard let self else {
                return .init(content: [.text(text: "server gone", annotations: nil, _meta: nil)], isError: true)
            }
            return await self.callTool(name: params.name, arguments: params.arguments)
        }

    }

    // MARK: - Tool catalog

    private static func toolsCatalog() -> [Tool] {
        [
            Tool(name: "list_terminals",
                 description: "List all terminals in the Orchestrator tree (running + paused).",
                 inputSchema: .object(["type": .string("object"), "properties": .object([:])])),
            Tool(name: "new_agent_terminal",
                 description: "Spawn a new agent terminal — this is the ONLY way to create a worker the PM can reach via send_agent_message / send_message. `engine` picks the CLI: `claude` (default, Claude Code with the orchestrator channel) or `grok` (Grok Build with the orchestrator MCP server; channel messages to it are typed into its prompt when it is idle, and it replies with send_message — `agent`, `model` (a Grok model id such as `grok-4.7`) and `effort` work the same way, the agent file's body becoming its instructions). Pass `name` for the sidebar title (e.g. `backend`, `frontend`). `parent_is_self: true` makes the new terminal a child of the caller; otherwise pass `parent_id` explicitly. `cwd` is optional — defaults to the caller's cwd; a relative path resolves against the caller's cwd. `agent` is optional — when set to the name of a subagent under `<projectRoot>/.claude/agents/<name>.md` (e.g. `\"orc-pr-reviewer\"`), the spawn passes `--agent <name>` so the boot reads that file's frontmatter (tools whitelist excludes MCP, model, mcpServers, etc.) AND loads the file's markdown body as the terminal's system prompt — the terminal IS that subagent. Because the body is already its system prompt, a later send_agent_message to this terminal delivers only the per-task brief, not the body again. Without `agent` the terminal is a default-identity Claude. Subagent file must exist or the call fails before spawning. The chosen `agent` is persisted; the terminal rehydrates with the same identity after an Orchestrator restart. `model` is optional — when set (e.g. `\"opus\"`, `\"sonnet\"`, `\"haiku\"`, or a full id like `\"claude-opus-4-8\"`) the spawn passes `--model <id>`, which outranks any `model:` in the agent file's frontmatter. Omit it to use Claude Code's configured default. `model` is also persisted and re-applied on rehydrate. `effort` is optional (`low|medium|high|xhigh|max`) and passes `--effort`, outranking the agent file's `effort:`.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "name": .object(["type": .string("string")]),
                        "parent_is_self": .object(["type": .string("boolean")]),
                        "parent_id": .object(["type": .string("string")]),
                        "cwd": .object(["type": .string("string")]),
                        "agent": .object(["type": .string("string")]),
                        "model": .object(["type": .string("string")]),
                        "effort": .object(["type": .string("string")]),
                        "engine": .object(["type": .string("string"), "enum": .array([.string("claude"), .string("grok")])]),
                    ]),
                 ])),
            Tool(name: "close_terminal",
                 description: "Close a terminal and cascade-kill its children. Defaults to self.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "id": .object(["type": .string("string")]),
                    ]),
                 ])),
            Tool(name: "compact_terminal",
                 description: "Compact a Claude terminal's context by typing `/compact [instructions]` at its prompt (a plain message saying /compact does nothing). `id` is a UUID, sidebar title or name:<8hex> address; omit it to compact yourself. Idle → runs now; busy → queued until its current turn ends. You get a COMPACTED status message on your channel when it finishes.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "id": .object(["type": .string("string")]),
                        "instructions": .object([
                            "type": .string("string"),
                            "description": .string("Optional focus for the summary, e.g. 'keep the failing test output and the plan'."),
                        ]),
                    ]),
                 ])),
            Tool(name: "homework_check_on",
                 description: "Turn the homework check on for your own terminal (Always On) while you investigate or debug without owning a feature: when you finish a turn that names files or knowledge documents you have not read, or a message to you does, you are told which to read first. `mode: \"automatic\"` hands it back to the default (on only while you own a feature in Discovery, Design or Approval). It can't turn the check off: that is the operator's, from the tab menu.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "mode": .object(["type": .string("string"), "enum": .array([.string("on"), .string("automatic")])]),
                    ]),
                 ])),
            Tool(name: "queue_prompt",
                 description: "Line up a prompt for an agent terminal without interrupting it: it goes into that terminal's \"Up next\" queue and is typed in, one item per turn, 10s after a turn ends with the agent done (not when the turn ends with a question, a dialog, background work still running, or the user typing there). Use it for follow-up work a busy worker should do next with the context it already has; a channel message (send_message) reaches it mid-turn instead. `id` is a UUID, sidebar title or name:<8hex> address; omit it for yourself. `position` is `end` (default) or `front`. Omit `text` to just read the queue. Returns the queue and why it is holding, if it is.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "id": .object(["type": .string("string")]),
                        "text": .object(["type": .string("string")]),
                        "position": .object(["type": .string("string"), "enum": .array([.string("end"), .string("front")])]),
                    ]),
                 ])),
            Tool(name: "tracked_issue_add",
                 description: "Track an issue you identified, in the Issues tool window beside your terminal (this conversation's own list, not the project's Issues tracker). Use these tracked_issue_* tools whenever the user asks you to track issues (\"track the issues\", \"keep a list of what you find\"), and keep each issue's status current as you work: new (found), discussed (talked through with the user, the way forward agreed or set aside), in_progress (you are working on it now), done (fixed or closed). Pass one issue as title (+ detail, location like path/file.swift:42, status) or several at once as issues: [{title, detail?, location?, status?}]. Each gets a number (#n) to refer to it by. Returns the whole list.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "title": .object(["type": .string("string"), "description": .string("One line naming the issue.")]),
                        "detail": .object(["type": .string("string"), "description": .string("What is wrong and why it matters, in a few sentences.")]),
                        "location": .object(["type": .string("string"), "description": .string("Where it is: path/to/file.swift:42, a screen, an endpoint.")]),
                        "status": trackedIssueStatusSchema,
                        "issues": .object([
                            "type": .string("array"),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "title": .object(["type": .string("string")]),
                                    "detail": .object(["type": .string("string")]),
                                    "location": .object(["type": .string("string")]),
                                    "status": trackedIssueStatusSchema,
                                ]),
                                "required": .array([.string("title")]),
                            ]),
                        ]),
                        "terminal": .object(["type": .string("string"), "description": .string("Another agent terminal's list (UUID, title or name:<8hex>); omit for your own.")]),
                    ]),
                 ])),
            Tool(name: "tracked_issue_update",
                 description: "Change a tracked issue: its status (new, discussed, in_progress, done), note (what was decided, or how it was fixed), title, detail or location. Mark an issue discussed once you and the user have talked it through, in_progress when you start working on it, done once it is fixed or closed. `numbers` changes the status / note of several at once. An empty string clears detail, location or note. Returns the whole list.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "number": .object(["type": .string("integer")]),
                        "numbers": .object(["type": .string("array"), "items": .object(["type": .string("integer")])]),
                        "status": trackedIssueStatusSchema,
                        "note": .object(["type": .string("string")]),
                        "title": .object(["type": .string("string")]),
                        "detail": .object(["type": .string("string")]),
                        "location": .object(["type": .string("string")]),
                        "terminal": .object(["type": .string("string")]),
                    ]),
                 ])),
            Tool(name: "tracked_issues",
                 description: "Read the issues tracked in your Issues tool window (number, title, status, detail, location, note) and the count per status. `status` narrows the list. The user can change a status or remove an issue from the window, so read it again before reporting on them.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "status": trackedIssueStatusSchema,
                        "terminal": .object(["type": .string("string")]),
                    ]),
                 ])),
            Tool(name: "tracked_issue_remove",
                 description: "Remove a tracked issue (one that turned out not to be an issue, or a duplicate). A fixed one is marked done instead. Numbers are never reused.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "number": .object(["type": .string("integer")]),
                        "numbers": .object(["type": .string("array"), "items": .object(["type": .string("integer")])]),
                        "terminal": .object(["type": .string("string")]),
                    ]),
                 ])),
            Tool(name: "rename_terminal",
                 description: "Set a terminal's sidebar title.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "id": .object(["type": .string("string")]),
                        "name": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("id"), .string("name")]),
                 ])),
            Tool(name: "select_terminal",
                 description: "Make a terminal the active one in Orchestrator's UI.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "id": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("id")]),
                 ])),
            Tool(name: "list_agents",
                 description: "List all terminals with whether they currently have a Claude instance subscribed for messages.",
                 inputSchema: .object(["type": .string("object"), "properties": .object([:])])),
            Tool(name: "create_worktree",
                 description: "Provision a fresh git worktree forked off the project's default branch, fully seeded with .mcp.json / .claude/ (so a Claude spawned inside it has the orchestrator MCP server and skills). One server-side transaction: `git worktree add` + ProjectInitializer + node-PM detection. `hint` is an optional slug fragment for the branch name. `base` optionally overrides the fork point (a manager integrating its workers passes its own branch); when omitted it defaults to the project's configured default branch. The base branch is first brought up to date with its remote (fetch + fast-forward only; local commits are never touched); a local branch with no upstream that the remote never had is forked as it is. Returns `{ worktree_path, branch, base, base_sync, base_sync_message, base_up_to_date, node_install_prefix }` — `base_sync` is a code: `no_upstream` (no remote branch to sync with, e.g. a local manager branch), `up_to_date`, `fast_forwarded`, `local_ahead`, `diverged`, `blocked` or `fetch_failed`, and `base_sync_message` says it in a sentence; `base_up_to_date` is false only for `diverged`, `blocked` and `fetch_failed`, where the worktree was forked from the local branch anyway; `worktree_path` is an absolute path ready to pass as `new_agent_terminal`'s `cwd`; `node_install_prefix` is `\"pnpm install\"` / `\"yarn install\"` / `\"npm install\"` or null. On a known failure the result is instead `{ error, message }` where `error` is one of `default_branch_unset` (no default branch configured), `default_branch_stale` (configured branch no longer exists locally), or `worktree_create_failed` (git or init failed) — check for an `error` key before using the result.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "hint": .object(["type": .string("string")]),
                        "base": .object(["type": .string("string")]),
                    ]),
                 ])),
            Tool(name: "remove_worktree",
                 description: "Remove a linked worktree of this project once its work is merged, e.g. a worker's after you merged its branch into yours. Never discards work: refuses the project's main checkout, a path git doesn't list as this project's worktree (or one outside <project>-worktrees/ and .claude/worktrees/), uncommitted changes, and, with `merged_into`, a worktree whose branch is not an ancestor of that branch (`git merge-base --is-ancestor`). Closes the terminals and runs still working in it first (not your own: removing the checkout you work in is refused), then `git worktree remove`, and with `delete_branch: true` deletes its branch with `git branch -d` (never -D), run where `merged_into` is checked out, else in your checkout, so git itself checks the merge again. Also drops what create_worktree recorded for it. Returns `{ removed_worktree, branch, branch_deleted, closed_terminals, folder_left_behind, merged_into?, branch_error?, note? }` (`branch_error` when the worktree is gone but git refused to delete the branch), or `{ error, message }` with `error` one of `not_a_worktree`, `main_checkout`, `dirty`, `not_merged`, `remove_failed`.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "worktree_path": .object(["type": .string("string"), "description": .string("Absolute path of the worktree (create_worktree's worktree_path).")]),
                        "delete_branch": .object(["type": .string("boolean"), "description": .string("Also delete the worktree's branch with git branch -d.")]),
                        "merged_into": .object(["type": .string("string"), "description": .string("Refuse unless the worktree's branch is merged into this branch (usually your own).")]),
                    ]),
                    "required": .array([.string("worktree_path")]),
                 ])),
            Tool(name: "project_settings",
                 description: "This project's settings that agents follow: `worker_integration` — what a manager does with a worker's worktree branch once it accepts the result: `handoff` (default: report the worktree path and branch to the user, merging is their call) or `merge-into-manager` (merge it into your own branch in your own checkout, remove the worker's worktree and branch with remove_worktree, run the project's gates there) — and `default_branch` (what create_worktree forks from without a `base`). Pass `worker_integration` only when the user asks you to change it. Returns `{ project_root, worker_integration, default_branch }`.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "worker_integration": .object(["type": .string("string"), "enum": .array([.string("handoff"), .string("merge-into-manager")])]),
                    ]),
                 ])),
            Tool(name: "send_message",
                 description: "Send a message to another terminal's Claude. `to` is a UUID or sidebar title. Types: 'task', 'result', 'status', 'question'.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "to": .object(["type": .string("string")]),
                        "type": .object(["type": .string("string")]),
                        "content": .object(["type": .string("string")]),
                        "reply_to": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("to"), .string("type"), .string("content")]),
                 ])),
            Tool(name: "get_messages",
                 description: "Retrieve recent messages from an inbox. Defaults to the current session's inbox.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "session_id": .object(["type": .string("string")]),
                        "limit": .object(["type": .string("number")]),
                    ]),
                 ])),
            // Subagent/skill .md CRUD tools are intentionally not advertised
            // here — agents edit those files directly (Read / Write / Edit):
            //   subagents: <projectRoot>/.claude/agents/<name>.md
            //   skills:    <projectRoot>/.claude/skills/<name>/SKILL.md
            Tool(name: "send_agent_message",
                 description: "Load a subagent definition from .claude/agents/<agent>.md, strip its YAML frontmatter, substitute {{UPPER_SNAKE}} placeholders in the body, and deliver a 'task' channel message. Auto-injects {{MANAGER_ADDRESS}} (=sender \"name:short-uuid\") and {{ROLE}} (=recipient displayTitle). Rejects the send if any {{...}} tokens remain unresolved (the full body is always rendered as this validation guard). Delivery: if the recipient already booted with `--agent <agent>` (the body is then its system prompt), only the per-task brief — your placeholders — is delivered, not the body again; a plain-Claude recipient gets the full rendered body. The response's `delivery_mode` field reports `brief-only` or `full-body`.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "to": .object(["type": .string("string")]),
                        "agent": .object(["type": .string("string")]),
                        "placeholders": .object(["type": .string("object")]),
                        "reply_to": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("to"), .string("agent")]),
                 ])),
            // `ask_agent` tool intentionally not exposed. The synchronous
            // spawn-and-block pattern raced against the spawned child's MCP
            // initialize handshake: a fresh `orc mcp` could `subscribe`
            // (satisfying the parent's `has_subscriber=true` check) and fire
            // the auto-ready ping BEFORE Claude Code's MCP client had armed
            // its `notifications/claude/channel` listener — so the dispatch
            // landed in the broker buffer but never reached the model.
            // Callers now use the standard flow instead: `new_agent_terminal`
            // → wait for the child's own `ready` channel message →
            // `send_agent_message` → await the `result` event → `close_terminal`.
            Tool(name: "list_localhost_subdomains",
                 description: "List the HTTPS localhost subdomain mappings currently configured by setup-local-https (https://<sub>.localhost -> localhost:<port>). Reads ~/.local/dev-certs/{Caddyfile|nginx.conf} + domains.txt. Returns `{ proxy, mappings: [{subdomain, target, url}], domains }`. Empty when local HTTPS hasn't been set up yet.",
                 inputSchema: .object(["type": .string("object"), "properties": .object([:])])),
            Tool(name: "create_localhost_subdomain",
                 description: "Register a new https://<sub>.localhost subdomain that reverse-proxies to localhost:<port>. Spawns a NEW top-level Orchestrator terminal running the bundled setup-local-https.sh — the user MUST answer the sudo prompts for first-time setup (port 443, LaunchDaemon install) in that terminal. Returns `{ terminal_id, url, subdomain, target }`. Tell the user to watch the new terminal; you can `select_terminal` with terminal_id to bring it forward. `subdomain`: bare label (e.g. `backend`) — the .localhost suffix is added automatically. `target`: a port like `8080` or full `localhost:8080`.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "subdomain": .object(["type": .string("string")]),
                        "target": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("subdomain"), .string("target")]),
                 ])),
            Tool(name: "create_reminder",
                 description: "Create a reminder that RINGS on the user's iPhone as a real alarm (AlarmKit via the Orchestrator iOS app — rings like the Clock app, overrides Silent/Focus, keeps ringing until stopped). This is the ONLY reminder system; there are no Apple Reminders. `title` required (shown on the alarm screen — keep it short); `due` required — `yyyy-MM-dd` (→ 09:00 local) or an ISO8601 date-time in local time (e.g. `2026-09-03T10:00`). Optional: `note` (extra detail, shown in the app); `pre_alerts` — array of leads BEFORE due, each an alarm of its own: `-1w`, `-2d`, `-1d`, `-3h`, `-15m`, `0` (= at due). Default `[\"0\"]`; the at-due alarm is only included if you list `0`, so e.g. `[\"-1w\",\"-2d\",\"-1d\",\"0\"]` gives four alarms; `recurrence` — `{frequency: daily|weekly|monthly|yearly, interval?: n (every n units, e.g. weekly+2 = every two weeks), days_of_week?: [monday,…] (weekly only), until?: yyyy-MM-dd | count?: n}`. Monthly/yearly repeat on the due date's day/date. Delivery: the Mac pushes alarms straight to the paired iPhone when it is connected (same Wi-Fi); otherwise the phone picks them up the next time it reaches the Mac (app opened or refreshed in the background) — the returned `message` says exactly what happened; relay it verbatim. Returns `{reminder:{id, title, due, due_local, next_due_local, pre_alerts, recurrence?, alerts:[{fire_at_local, lead, status: pending|scheduled|failed}], completed}, message}`.",
                 inputSchema: reminderFieldsSchema(required: ["title", "due"])),
            Tool(name: "update_reminder",
                 description: "Update any subset of a reminder's fields by `id` (from list_reminders / create_reminder): `title`, `note` (\"\" clears), `due`, `pre_alerts` (replaces the whole list), `recurrence` (object, or \"none\" to stop repeating), `completed` (bool; false re-opens). Changing `due` or `recurrence` re-plans every alarm on the phone. Returns the updated reminder + delivery `message`.",
                 inputSchema: reminderFieldsSchema(required: ["id"])),
            Tool(name: "get_reminder",
                 description: "Fetch one reminder's full detail by `id`, including every scheduled alarm (`alerts`) with its phone delivery status.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["id": .object(["type": .string("string")])]),
                    "required": .array([.string("id")]),
                 ])),
            Tool(name: "list_reminders",
                 description: "List reminders, soonest next occurrence first. Optional filters: `include_completed` (default false), `due_within_days` (next occurrence within N days), `search` (case-insensitive substring over title + note). Each item carries `next_due_local`, `pre_alerts`, `recurrence?` and its upcoming `alerts` with delivery status (`pending` = not yet confirmed by the phone, `scheduled` = confirmed, `failed` = the phone refused — see `error`).",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "include_completed": .object(["type": .string("boolean")]),
                        "due_within_days": .object(["type": .string("number")]),
                        "search": .object(["type": .string("string")]),
                    ]),
                 ])),
            Tool(name: "complete_reminder",
                 description: "Mark a reminder done by `id`. Non-repeating: done for good, its alarms are removed from the phone. Repeating: only the current occurrence is done — its remaining alarms are removed and the next occurrence stays scheduled.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["id": .object(["type": .string("string")])]),
                    "required": .array([.string("id")]),
                 ])),
            Tool(name: "delete_reminder",
                 description: "Permanently delete a reminder by `id` and remove all its alarms from the phone. Prefer complete_reminder unless the user asked for removal.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["id": .object(["type": .string("string")])]),
                    "required": .array([.string("id")]),
                 ])),
            Tool(name: "speak",
                 description: "Speak text aloud to the user through Orchestrator's built-in narrator voice (local TTS on this Mac — queued, volume-normalised, interruptible). Use for short spoken replies — a one-to-two-sentence gist — not for reading long content verbatim. Returns immediately; audio plays asynchronously.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "text": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("text")]),
                 ])),
            // `list_runs` and `read_run` MCP tools intentionally removed —
            // run configs live as JSON files at `<projectRoot>/.orchestrator/runs/*.json`
            // and agents can `ls` / `cat` them directly. `create_run` /
            // `update_run` stay because they enforce the name regex
            // `[A-Za-z0-9_.-]+` and duplicate-detection on write;
            // `tail_run_output` / `search_run_output` stay because they
            // read the in-memory PTY buffer that never hits disk. Control-
            // socket commands stay for the GUI sidebar.
            Tool(name: "create_run",
                 description: "Create a new run configuration at <projectRoot>/.orchestrator/runs/<name>.json. The `command` runs verbatim through the user's login shell when the human clicks Run in the sidebar — agents cannot start or stop runs. `name` must match `[A-Za-z0-9_.-]+`. Refuses if a config with that name already exists. `cwd` defaults to project root when omitted. `env_set` names one of the project's environments (Projects ▸ Environment; omitted = the project's active one, \"none\" = no environment); `env` holds ad hoc variables applied over the environment's, overriding a variable of the same name. Never put secrets in `env` (the file is committed): ask the human to add them to an environment, linked to their Passwords.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "name": .object(["type": .string("string")]),
                        "command": .object(["type": .string("string")]),
                        "cwd": .object(["type": .string("string")]),
                        "env": .object(["type": .string("object")]),
                        "env_set": .object(["type": .string("string")]),
                        "project_path": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("name"), .string("command")]),
                 ])),
            Tool(name: "update_run",
                 description: "Patch an existing run configuration. Only the fields you supply are changed; `new_name` (if different from `name`) renames the on-disk file as well. To clear `cwd`, `env` or `env_set` (back to the project's active environment), pass them explicitly as null.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "name": .object(["type": .string("string")]),
                        "new_name": .object(["type": .string("string")]),
                        "command": .object(["type": .string("string")]),
                        "cwd": .object(["type": .string("string")]),
                        "env": .object(["type": .string("object")]),
                        "env_set": .object(["type": .string("string")]),
                        "project_path": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("name")]),
                 ])),
            // `delete_run` MCP tool intentionally removed — agents can
            // `rm <projectRoot>/.orchestrator/runs/<name>.json` directly.
            // Control-socket command stays for the GUI sidebar.
            Tool(name: "tail_run_output",
                 description: "Return the last N lines of a run's PTY output. Buffer is capped at 10,000 lines (the in-memory ceiling — agents should not expect log-archive depth). `lines` defaults to 100. Idle / never-started configs return `{lines: [], status: \"idle\"}` with no error. Failure-stuck runs return their frozen buffer until the user dismisses the tab. A run belongs to a checkout: by default the one you work in (your worktree, else the main checkout); pass `checkout` (a worktree path, or the project root for the main checkout) to read another.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "name": .object(["type": .string("string")]),
                        "lines": .object(["type": .string("number")]),
                        "checkout": .object(["type": .string("string")]),
                        "project_path": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("name")]),
                 ])),
            Tool(name: "search_run_output",
                 description: "Substring or regex search over one run's PTY output, or across every running / failure-stuck run in the project when `name` is omitted. Buffer is capped at 10,000 lines per run. `regex` defaults to false (plain substring); `max_matches` defaults to 100 and is hard-capped at 100. Returns `{matches: [{run_name, line_number, line}]}`. With `name`, searches that config's run in your checkout (or `checkout`, as in `tail_run_output`).",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "name": .object(["type": .string("string")]),
                        "pattern": .object(["type": .string("string")]),
                        "regex": .object(["type": .string("boolean")]),
                        "max_matches": .object(["type": .string("number")]),
                        "checkout": .object(["type": .string("string")]),
                        "project_path": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("pattern")]),
                 ])),
            Tool(name: "cancel_task",
                 description: "Cooperatively cancel a worker's in-flight task. Delivers an `interrupt` channel message (type=\"interrupt\", reply_to=<task_id>) instructing the recipient to stop work and ack with a `result` tagged to the original task id. The Claude session stays alive — this is NOT a PTY signal or process kill. If the worker fails to acknowledge within ~30s, fall back to `close_terminal` (the heavy hammer that terminates the terminal and its children).",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "to": .object(["type": .string("string")]),
                        "task_id": .object(["type": .string("string")]),
                        "reason": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("to"), .string("task_id")]),
                 ])),

            Tool(name: "pr_review_instructions",
                 description: "How to review a pull request: the operator's review instructions, the shared ones plus this project's own section. A pull-request reviewer calls it first and follows it; call it again when asked to re-read them. No arguments.",
                 inputSchema: .object(["type": .string("object"), "properties": .object([:])])),
            Tool(name: "pr_context",
                 description: "For a pull-request reviewer terminal: the PR you were started on — number, title, author, base, head_sha, url, body (the PR description), checks, changed files, the worktree path you run in, and the findings filed so far. No arguments; the review is resolved from your session.",
                 inputSchema: .object(["type": .string("object"), "properties": .object([:])])),
            Tool(name: "pr_list_findings",
                 description: "Findings filed on the pull request you are reviewing: {findings: [{id, severity, title, path, line, body, evidence, origin, included}]}.",
                 inputSchema: .object(["type": .string("object"), "properties": .object([:])])),
            Tool(name: "pr_add_finding",
                 description: "File one finding on the pull request you are reviewing. `severity` is blocking | should_fix | nit. `title` is one line. `path` (repo-relative) and `line` (in the PR head's version of the file) anchor the inline comment; omit both for a finding about the PR itself. `body` is the inline comment text as the operator will post it — address the author, say what is wrong and what to do. `evidence` is optional (what you read to conclude it, file:line). Returns the finding and a `message`.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "severity": .object(["type": .string("string"), "enum": .array([.string("blocking"), .string("should_fix"), .string("nit")])]),
                        "title": .object(["type": .string("string")]),
                        "path": .object(["type": .string("string")]),
                        "line": .object(["type": .string("number")]),
                        "body": .object(["type": .string("string")]),
                        "evidence": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("severity"), .string("title"), .string("body")]),
                 ])),
            Tool(name: "pr_update_finding",
                 description: "Change a finding you filed (by `id`): severity, title, path, line, body, evidence — only the fields given. The operator's own edits to the comment text are never overwritten.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "id": .object(["type": .string("string")]),
                        "severity": .object(["type": .string("string"), "enum": .array([.string("blocking"), .string("should_fix"), .string("nit")])]),
                        "title": .object(["type": .string("string")]),
                        "path": .object(["type": .string("string")]),
                        "line": .object(["type": .string("number")]),
                        "body": .object(["type": .string("string")]),
                        "evidence": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("id")]),
                 ])),
            Tool(name: "pr_delete_finding",
                 description: "Withdraw a finding you filed (by `id`), e.g. after the discussion showed it was wrong.",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["id": .object(["type": .string("string")])]),
                    "required": .array([.string("id")]),
                 ])),
            Tool(name: "doctor",
                 description: "Check everything Orchestrator leans on — CLIs (git, gh, claude, grok, node/pnpm, and the ffmpeg / ffprobe / uv the app ships), on-device models, integrations (keychain secrets + reachability), permissions and local services — and report what is installed, logged in, missing or degraded, with the fix for each. Call it when the user asks whether things are set up, or before a feature that needs an external tool. Relay `message` verbatim; `checks[]` has the detail (`status` ok | attention | missing | off, `impact`, `fix`, `needed_by`). `feature` limits the run to checks a feature needs (e.g. `pull-requests`).",
                 inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["feature": .object(["type": .string("string")])]),
                 ])),
        ] + VideoWatchTools.catalog + [AskGrokTool.tool, GrokImageTool.tool, GrokVideoTool.tool] + XDraftTools.catalog + SecurityTools.catalog + DatabaseTools.catalog + DatabaseFindingsTools.catalog + ProjectDocsTools.catalog
    }

    // MARK: - Tool dispatch

    private func callTool(name: String, arguments: [String: MCP.Value]?) async -> CallTool.Result {
        let args = arguments ?? [:]
        switch name {
        case "list_terminals":
            return await relay(cmd: "list_terminals")
        case "new_agent_terminal":
            var cmdArgs: [String: AnyCodable] = [:]
            if let n = args["name"]?.stringValue, !n.isEmpty { cmdArgs["name"] = AnyCodable(n) }
            if args["parent_is_self"]?.boolValue == true {
                cmdArgs["parent"] = AnyCodable(sessionID.uuidString)
            } else if let p = args["parent_id"]?.stringValue, !p.isEmpty {
                cmdArgs["parent"] = AnyCodable(p)
            } else {
                // Default to self so spawned workers land under the caller even
                // if the caller forgot to set parent_is_self. The control
                // server still requires a valid parent and will reject if
                // the sessionID isn't resolvable.
                cmdArgs["parent"] = AnyCodable(sessionID.uuidString)
            }
            if let c = args["cwd"]?.stringValue, !c.isEmpty { cmdArgs["cwd"] = AnyCodable(c) }
            if let a = args["agent"]?.stringValue, !a.isEmpty { cmdArgs["agent"] = AnyCodable(a) }
            if let m = args["model"]?.stringValue, !m.isEmpty { cmdArgs["model"] = AnyCodable(m) }
            if let e = args["effort"]?.stringValue, !e.isEmpty { cmdArgs["effort"] = AnyCodable(e) }
            if let g = args["engine"]?.stringValue, !g.isEmpty { cmdArgs["engine"] = AnyCodable(g) }
            return await relay(cmd: "new_agent_terminal", args: cmdArgs)
        case "close_terminal":
            var cmdArgs: [String: AnyCodable] = [:]
            if let id = args["id"]?.stringValue, !id.isEmpty {
                cmdArgs["id"] = AnyCodable(id)
            } else {
                cmdArgs["id"] = AnyCodable(sessionID.uuidString)
            }
            return await relay(cmd: "close_terminal", args: cmdArgs)
        case "compact_terminal":
            var cmdArgs: [String: AnyCodable] = ["from": AnyCodable(sessionID.uuidString)]
            if let id = args["id"]?.stringValue, !id.isEmpty { cmdArgs["id"] = AnyCodable(id) }
            if let i = args["instructions"]?.stringValue, !i.isEmpty { cmdArgs["instructions"] = AnyCodable(i) }
            return await relay(cmd: "compact_terminal", args: cmdArgs)
        case "homework_check_on":
            var cmdArgs: [String: AnyCodable] = ["from": AnyCodable(sessionID.uuidString)]
            if let m = args["mode"]?.stringValue, !m.isEmpty { cmdArgs["mode"] = AnyCodable(m) }
            return await relay(cmd: "set_homework_check", args: cmdArgs)
        case "queue_prompt":
            // An argument it doesn't know is refused, never dropped: dropping
            // `prompt` turned an add into a list that reported success.
            let unknown = args.keys.filter { !["id", "text", "position"].contains($0) }.sorted()
            if !unknown.isEmpty {
                return errorResult("unknown argument \(unknown.joined(separator: ", ")): queue_prompt takes id, text, position (the prompt goes in text)")
            }
            var cmdArgs: [String: AnyCodable] = ["from": AnyCodable(sessionID.uuidString)]
            if let id = args["id"]?.stringValue, !id.isEmpty { cmdArgs["id"] = AnyCodable(id) }
            if let t = args["text"]?.stringValue { cmdArgs["text"] = AnyCodable(t) }
            if let p = args["position"]?.stringValue, !p.isEmpty { cmdArgs["position"] = AnyCodable(p) }
            return await relay(cmd: "queue_prompt", args: cmdArgs)
        case "tracked_issues", "tracked_issue_add", "tracked_issue_update", "tracked_issue_remove":
            // Passed through whole: the app checks every argument and
            // refuses one it doesn't know, so nothing is dropped here.
            var cmdArgs: [String: AnyCodable] = args.mapValues { AnyCodable($0.anyValue) }
            cmdArgs["from"] = AnyCodable(sessionID.uuidString)
            return await relay(cmd: name, args: cmdArgs)
        case "rename_terminal":
            guard let id = args["id"]?.stringValue,
                  let nm = args["name"]?.stringValue else {
                return errorResult("id and name required")
            }
            return await relay(cmd: "rename_terminal", args: [
                "id": AnyCodable(id), "name": AnyCodable(nm),
            ])
        case "select_terminal":
            guard let id = args["id"]?.stringValue else { return errorResult("id required") }
            return await relay(cmd: "select_terminal", args: ["id": AnyCodable(id)])
        case "list_agents":
            return await relay(cmd: "list_agents")
        case "create_worktree":
            var cmdArgs: [String: AnyCodable] = [:]
            if let h = args["hint"]?.stringValue, !h.isEmpty { cmdArgs["hint"] = AnyCodable(h) }
            if let b = args["base"]?.stringValue, !b.isEmpty { cmdArgs["base"] = AnyCodable(b) }
            // Who's asking: the app records this agent's checkout as the
            // worktree's owner (the worktree picker nests it there).
            cmdArgs["session_id"] = AnyCodable(sessionID.uuidString)
            return await relay(cmd: "create_worktree", args: cmdArgs)
        case "remove_worktree":
            guard let path = args["worktree_path"]?.stringValue, !path.isEmpty else { return errorResult("worktree_path required") }
            var cmdArgs: [String: AnyCodable] = ["worktree_path": AnyCodable(path)]
            if let d = args["delete_branch"]?.boolValue { cmdArgs["delete_branch"] = AnyCodable(d) }
            if let m = args["merged_into"]?.stringValue, !m.isEmpty { cmdArgs["merged_into"] = AnyCodable(m) }
            // Who's asking: the caller's own checkout is never removed, and
            // `git branch -d` runs there when `merged_into` isn't checked out.
            cmdArgs["session_id"] = AnyCodable(sessionID.uuidString)
            return await relay(cmd: "remove_worktree", args: cmdArgs)
        case "project_settings":
            var cmdArgs: [String: AnyCodable] = [:]
            if let w = args["worker_integration"]?.stringValue, !w.isEmpty { cmdArgs["worker_integration"] = AnyCodable(w) }
            return await relay(cmd: "project_settings", args: cmdArgs)
        case "send_message":
            guard let to = args["to"]?.stringValue,
                  let type = args["type"]?.stringValue,
                  let content = args["content"]?.stringValue else {
                return errorResult("to/type/content required")
            }
            var cmdArgs: [String: AnyCodable] = [
                "to": AnyCodable(to),
                "type": AnyCodable(type),
                "content": AnyCodable(content),
                "from": AnyCodable(sessionID.uuidString),
            ]
            if let r = args["reply_to"]?.stringValue { cmdArgs["reply_to"] = AnyCodable(r) }
            return await relay(cmd: "send_message", args: cmdArgs)
        case "get_messages":
            var cmdArgs: [String: AnyCodable] = [:]
            cmdArgs["session_id"] = AnyCodable(args["session_id"]?.stringValue ?? sessionID.uuidString)
            if let limit = args["limit"]?.intValue { cmdArgs["limit"] = AnyCodable(limit) }
            return await relay(cmd: "get_messages", args: cmdArgs)
        case "send_agent_message":
            guard let to = args["to"]?.stringValue, !to.isEmpty,
                  let agent = args["agent"]?.stringValue, !agent.isEmpty else {
                return errorResult("to and agent required")
            }
            var cmdArgs: [String: AnyCodable] = [
                "to": AnyCodable(to),
                "agent": AnyCodable(agent),
                "from": AnyCodable(sessionID.uuidString),
            ]
            if let r = args["reply_to"]?.stringValue { cmdArgs["reply_to"] = AnyCodable(r) }
            if case .object(let placeholderDict)? = args["placeholders"] {
                var out: [String: String] = [:]
                for (k, v) in placeholderDict {
                    if case .string(let s) = v { out[k] = s }
                    else if case .int(let i) = v { out[k] = String(i) }
                    else if case .double(let d) = v { out[k] = String(d) }
                    else if case .bool(let b) = v { out[k] = String(b) }
                }
                cmdArgs["placeholders"] = AnyCodable(out)
            }
            return await relay(cmd: "send_agent_message", args: cmdArgs)
        // `ask_agent` case removed — tool no longer exposed. See note in
        // toolsCatalog().
        case "list_localhost_subdomains":
            return await relay(cmd: "list_localhost_subdomains")
        case "create_localhost_subdomain":
            guard let sub = args["subdomain"]?.stringValue, !sub.isEmpty,
                  let target = args["target"]?.stringValue, !target.isEmpty else {
                return errorResult("subdomain and target required")
            }
            return await relay(cmd: "create_localhost_subdomain", args: [
                "subdomain": AnyCodable(sub),
                "target": AnyCodable(target),
            ])
        case "create_reminder":
            guard let title = args["title"]?.stringValue, !title.isEmpty,
                  let due = args["due"]?.stringValue, !due.isEmpty else {
                return errorResult("title and due required")
            }
            return await relay(cmd: "create_reminder", args: args.mapValues { AnyCodable($0.anyValue) })
        case "update_reminder":
            guard let id = args["id"]?.stringValue, !id.isEmpty else {
                return errorResult("id required")
            }
            return await relay(cmd: "update_reminder", args: args.mapValues { AnyCodable($0.anyValue) })
        case "get_reminder":
            guard let id = args["id"]?.stringValue, !id.isEmpty else {
                return errorResult("id required")
            }
            return await relay(cmd: "get_reminder", args: ["id": AnyCodable(id)])
        case "list_reminders":
            var cmdArgs: [String: AnyCodable] = [:]
            if let v = args["search"]?.stringValue, !v.isEmpty { cmdArgs["search"] = AnyCodable(v) }
            if let v = args["include_completed"]?.boolValue { cmdArgs["include_completed"] = AnyCodable(v) }
            if let v = args["due_within_days"]?.intValue { cmdArgs["due_within_days"] = AnyCodable(v) }
            return await relay(cmd: "list_reminders", args: cmdArgs)
        case "complete_reminder":
            guard let id = args["id"]?.stringValue, !id.isEmpty else {
                return errorResult("id required")
            }
            return await relay(cmd: "complete_reminder", args: ["id": AnyCodable(id)])
        case "delete_reminder":
            guard let id = args["id"]?.stringValue, !id.isEmpty else {
                return errorResult("id required")
            }
            return await relay(cmd: "delete_reminder", args: ["id": AnyCodable(id)])
        case "speak":
            guard let text = args["text"]?.stringValue,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return errorResult("text required")
            }
            return await relay(cmd: "speak", args: ["text": AnyCodable(text)])
        case "create_run":
            guard let n = args["name"]?.stringValue, !n.isEmpty,
                  let cmd = args["command"]?.stringValue, !cmd.isEmpty else {
                return errorResult("name and command required")
            }
            var cmdArgs = subagentArgs(from: args)
            cmdArgs["name"] = AnyCodable(n)
            cmdArgs["command"] = AnyCodable(cmd)
            if let cwd = args["cwd"]?.stringValue { cmdArgs["cwd"] = AnyCodable(cwd) }
            if case .object(let envDict)? = args["env"] {
                cmdArgs["env"] = AnyCodable(Self.stringifyEnv(envDict))
            }
            if let set = args["env_set"]?.stringValue, !set.isEmpty { cmdArgs["env_set"] = AnyCodable(set) }
            return await relay(cmd: "create_run", args: cmdArgs)
        case "update_run":
            guard let n = args["name"]?.stringValue, !n.isEmpty else {
                return errorResult("name required")
            }
            var cmdArgs = subagentArgs(from: args)
            cmdArgs["name"] = AnyCodable(n)
            if let nn = args["new_name"]?.stringValue, !nn.isEmpty {
                cmdArgs["new_name"] = AnyCodable(nn)
            }
            if let cmd = args["command"]?.stringValue { cmdArgs["command"] = AnyCodable(cmd) }
            // `cwd` and `env` both support explicit-null clears (per the
            // tool description). MCP.Value's `.null` round-trips through
            // AnyCodable as NSNull, which `envFromArgs` / the cwd setter
            // treat as "clear this field."
            if let cwdVal = args["cwd"] {
                if case .null = cwdVal { cmdArgs["cwd"] = AnyCodable(NSNull()) }
                else if let s = cwdVal.stringValue { cmdArgs["cwd"] = AnyCodable(s) }
            }
            if let envVal = args["env"] {
                if case .null = envVal { cmdArgs["env"] = AnyCodable(NSNull()) }
                else if case .object(let dict) = envVal {
                    cmdArgs["env"] = AnyCodable(Self.stringifyEnv(dict))
                }
            }
            if let setVal = args["env_set"] {
                if case .null = setVal { cmdArgs["env_set"] = AnyCodable(NSNull()) }
                else if let set = setVal.stringValue { cmdArgs["env_set"] = AnyCodable(set) }
            }
            return await relay(cmd: "update_run", args: cmdArgs)
        case "tail_run_output":
            guard let n = args["name"]?.stringValue, !n.isEmpty else {
                return errorResult("name required")
            }
            var cmdArgs = subagentArgs(from: args)
            cmdArgs["name"] = AnyCodable(n)
            if let lines = args["lines"]?.intValue { cmdArgs["lines"] = AnyCodable(lines) }
            if let c = args["checkout"]?.stringValue, !c.isEmpty { cmdArgs["checkout"] = AnyCodable(c) }
            return await relay(cmd: "tail_run_output", args: cmdArgs)
        case "search_run_output":
            guard let pattern = args["pattern"]?.stringValue, !pattern.isEmpty else {
                return errorResult("pattern required")
            }
            var cmdArgs = subagentArgs(from: args)
            cmdArgs["pattern"] = AnyCodable(pattern)
            if let n = args["name"]?.stringValue, !n.isEmpty { cmdArgs["name"] = AnyCodable(n) }
            if let r = args["regex"]?.boolValue { cmdArgs["regex"] = AnyCodable(r) }
            if let m = args["max_matches"]?.intValue { cmdArgs["max_matches"] = AnyCodable(m) }
            if let c = args["checkout"]?.stringValue, !c.isEmpty { cmdArgs["checkout"] = AnyCodable(c) }
            return await relay(cmd: "search_run_output", args: cmdArgs)
        case "cancel_task":
            guard let to = args["to"]?.stringValue, !to.isEmpty,
                  let taskID = args["task_id"]?.stringValue, !taskID.isEmpty else {
                return errorResult("to and task_id required")
            }
            let reason = args["reason"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let reasonLine = reason.isEmpty ? "No reason given." : reason
            let content = """
            Cancel requested for task \(taskID).
            \(reasonLine)
            Acknowledge by sending a `result` message with reply_to set to this task id, then stand by.
            """
            let cmdArgs: [String: AnyCodable] = [
                "to": AnyCodable(to),
                "type": AnyCodable("interrupt"),
                "content": AnyCodable(content),
                "reply_to": AnyCodable(taskID),
                "from": AnyCodable(sessionID.uuidString),
            ]
            return await relay(cmd: "send_message", args: cmdArgs)
        case "pr_context", "pr_list_findings", "pr_add_finding", "pr_update_finding", "pr_delete_finding":
            var cmdArgs: [String: AnyCodable] = ["session_id": AnyCodable(sessionID.uuidString)]
            for key in ["id", "severity", "title", "path", "body", "evidence"] {
                if let v = args[key]?.stringValue { cmdArgs[key] = AnyCodable(v) }
            }
            if let line = args["line"]?.intValue { cmdArgs["line"] = AnyCodable(line) }
            return await relay(cmd: name, args: cmdArgs)
        case "pr_review_instructions":
            // The markdown as it is, not JSON-escaped.
            let response = await request(OrchestratorShared.Request(cmd: name, args: ["session_id": AnyCodable(sessionID.uuidString)]))
            guard response.ok else { return errorResult(response.error ?? "unknown error") }
            let text = (response.result?.value as? [String: Any])?["instructions"] as? String ?? ""
            return .init(content: [.text(text: text, annotations: nil, _meta: nil)], isError: false)
        case "doctor":
            var cmdArgs: [String: AnyCodable] = [:]
            if let f = args["feature"]?.stringValue, !f.isEmpty { cmdArgs["feature"] = AnyCodable(f) }
            return await relay(cmd: "doctor", args: cmdArgs)

        case _ where VideoWatchTools.names.contains(name):
            return await videoWatchTool(name, args: args)
        case _ where SecurityTools.names.contains(name):
            return await securityTool(name, args: args)
        case _ where DatabaseTools.names.contains(name):
            return await databaseTool(name, args: args)
        case _ where DatabaseFindingsTools.names.contains(name):
            return await databaseFindingsTool(name, args: args)
        case _ where ProjectDocsTools.names.contains(name):
            return await projectDocsTool(name, args: args)

        case AskGrokTool.name:
            return await askGrokTool(args: args)

        case _ where XDraftTools.names.contains(name):
            return await xDraftTool(name, args: args)

        case GrokImageTool.name:
            return await grokImageTool(args: args)
        case GrokVideoTool.name:
            return await grokVideoTool(args: args)

        default:
            return errorResult("unknown tool: \(name)")
        }
    }

    /// Collapse an MCP `.object` value into a plain `[String: String]`.
    /// Values that aren't already strings are skipped — agents passing a
    /// bool or number for an env value will see it dropped rather than
    /// stringified silently into surprising shell input.
    private static func stringifyEnv(_ dict: [String: MCP.Value]) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in dict {
            if case .string(let s) = v { out[k] = s }
        }
        return out
    }

    private func subagentArgs(from args: [String: MCP.Value]) -> [String: AnyCodable] {
        var cmdArgs: [String: AnyCodable] = [:]
        if let proj = args["project_path"]?.stringValue, !proj.isEmpty {
            cmdArgs["project_path"] = AnyCodable(proj)
        } else {
            cmdArgs["session_id"] = AnyCodable(sessionID.uuidString)
        }
        return cmdArgs
    }

    // MARK: - Socket relay

    /// `compact`: one-line JSON without escaped slashes, for results an
    /// agent reads in bulk (the cve_* tools); pretty-printed otherwise.
    func relay(cmd: String, args: [String: AnyCodable] = [:], compact: Bool = false) async -> CallTool.Result {
        let response = await request(OrchestratorShared.Request(cmd: cmd, args: args))
        guard response.ok else {
            return errorResult(response.error ?? "unknown error")
        }
        let text: String
        let options: JSONSerialization.WritingOptions = compact ? [.sortedKeys, .withoutEscapingSlashes] : [.prettyPrinted, .sortedKeys]
        if let resultValue = response.result?.value,
           let data = try? JSONSerialization.data(withJSONObject: resultValue, options: options),
           let s = String(data: data, encoding: .utf8) {
            text = s
        } else {
            text = "ok"
        }
        return .init(content: [.text(text: text, annotations: nil, _meta: nil)], isError: false)
    }

    func errorResult(_ message: String) -> CallTool.Result {
        .init(content: [.text(text: message, annotations: nil, _meta: nil)], isError: true)
    }

    func request(_ req: OrchestratorShared.Request) async -> OrchestratorShared.Response {
        return await withCheckedContinuation { continuation in
            pending.register(req.id) { response in
                continuation.resume(returning: response)
            }
            do {
                try client.send(req)
            } catch {
                pending.drop(req.id)
                continuation.resume(returning: OrchestratorShared.Response(id: req.id, ok: false, error: "send: \(error)"))
            }
        }
    }

    // MARK: - Socket reader

    private nonisolated func socketReadLoop() {
        do {
            try client.streamLines { line in
                if let response = try? JSONDecoder().decode(OrchestratorShared.Response.self, from: line), !response.id.isEmpty {
                    self.deliverResponse(response)
                } else if let event = try? JSONDecoder().decode(Event.self, from: line), !event.event.isEmpty {
                    Task { await self.forwardEvent(event) }
                }
                return true
            }
        } catch {
            exit(0)
        }
    }

    private nonisolated func deliverResponse(_ response: OrchestratorShared.Response) {
        let handler = pending.take(response.id)
        handler?(response)
    }

    // MARK: - Channel notifications

    private func forwardEvent(_ event: Event) async {
        guard event.event == "channel_message", let raw = event.data.dict else { return }
        let content = (raw["content"] as? String) ?? ""
        let from = raw["from"] as? String
        let fromSessionID = raw["from_session_id"] as? String
        let type = raw["type"] as? String
        let msgID = raw["id"] as? String
        let replyTo = raw["reply_to"] as? String
        let ts = raw["timestamp"] as? String

        let params = ChannelNotification.Parameters(
            content: content,
            meta: ChannelNotification.Meta(
                from: from,
                fromSessionID: fromSessionID,
                type: type,
                id: msgID,
                replyTo: replyTo,
                timestamp: ts
            )
        )
        do {
            try await server.notify(MCP.Message<ChannelNotification>(
                method: ChannelNotification.name,
                params: params
            ))
        } catch {
            MCPTrace.log("forwardEvent: notify FAILED for msg=\(msgID ?? "?") error=\(error)")
        }
    }
}

// MARK: - Channel-aware initialize

/// Replacement for the SDK's `Initialize` method type. We need this because the
/// Swift SDK's `Server.Capabilities` is a fixed Codable struct with no
/// `experimental` field — but Claude Code's channels protocol requires
/// declaring `capabilities.experimental.claude/channel: {}` in the initialize
/// response. Without that declaration, Claude Code never registers a listener
/// for `notifications/claude/channel` from this server, and our handshake /
/// channel pushes are dropped silently on the receiving side.
///
/// Same `static let name = "initialize"` as the SDK's type, so registering this
/// via `withMethodHandler(ChannelInitialize.self)` overwrites the default
/// initialize handler at the `"initialize"` slot in the SDK's method router.
struct ChannelInitialize: MCP.Method {
    static let name: String = "initialize"

    /// Reuse the SDK's Initialize.Parameters — the request shape is unchanged.
    typealias Parameters = MCP.Initialize.Parameters

    struct ListChanged: Hashable, Codable, Sendable {
        let listChanged: Bool?
    }

    /// `[String: [String: String]]` for the experimental block — `claude/channel`
    /// maps to an empty object (`{}`), so we use a nested dict whose inner is
    /// always empty. Codable treats `[String: [String: String]]` as a JSON
    /// object of objects, which matches the spec.
    struct Capabilities: Hashable, Codable, Sendable {
        let experimental: [String: [String: String]]?
        let prompts: ListChanged?
        let tools: ListChanged?
    }

    struct ServerInfo: Hashable, Codable, Sendable {
        let name: String
        let version: String
    }

    struct Result: Hashable, Codable, Sendable {
        let protocolVersion: String
        let capabilities: Capabilities
        let serverInfo: ServerInfo
        let instructions: String?
    }
}

// MARK: - Channel notification type

struct ChannelNotification: MCP.Notification {
    static let name = "notifications/claude/channel"
    struct Parameters: Hashable, Codable, Sendable {
        let content: String
        let meta: Meta
        enum CodingKeys: String, CodingKey { case content, meta }
    }
    struct Meta: Hashable, Codable, Sendable {
        let from: String?
        let fromSessionID: String?
        let type: String?
        let id: String?
        let replyTo: String?
        let timestamp: String?
        enum CodingKeys: String, CodingKey {
            case from
            case fromSessionID = "from_session_id"
            case type, id
            case replyTo = "reply_to"
            case timestamp
        }
    }
}

// MARK: - MCP.Value helpers

extension MCP.Value {
    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }
    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }
    var intValue: Int? {
        if case .int(let i) = self { return i }
        if case .double(let d) = self { return Int(d) }
        return nil
    }
    var doubleValue: Double? {
        if case .double(let d) = self { return d }
        if case .int(let i) = self { return Double(i) }
        return nil
    }
    /// Plain-Swift mirror for pass-through into `AnyCodable` (nested
    /// objects/arrays included).
    var anyValue: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int(let i): return i
        case .double(let d): return d
        case .string(let s): return s
        case .array(let a): return a.map(\.anyValue)
        case .object(let o): return o.mapValues(\.anyValue)
        default: return NSNull()
        }
    }
}

/// The status of a tracked issue (`tracked_issue_*`).
private let trackedIssueStatusSchema: MCP.Value = .object([
    "type": .string("string"),
    "enum": .array([.string("new"), .string("discussed"), .string("in_progress"), .string("done")]),
])

/// Shared input schema for create_reminder / update_reminder.
private func reminderFieldsSchema(required: [String]) -> MCP.Value {
    let str: MCP.Value = .object(["type": .string("string")])
    return .object([
        "type": .string("object"),
        "properties": .object([
            "id": str,
            "title": str,
            "note": str,
            "due": str,
            "pre_alerts": .object(["type": .string("array"), "items": str]),
            "recurrence": .object([
                "type": .array([.string("object"), .string("string")]),
                "properties": .object([
                    "frequency": .object([
                        "type": .string("string"),
                        "enum": .array([.string("daily"), .string("weekly"), .string("monthly"), .string("yearly")]),
                    ]),
                    "interval": .object(["type": .string("integer")]),
                    "days_of_week": .object(["type": .string("array"), "items": str]),
                    "until": str,
                    "count": .object(["type": .string("integer")]),
                ]),
            ]),
            "completed": .object(["type": .string("boolean")]),
        ]),
        "required": .array(required.map { .string($0) }),
    ])
}

// MARK: - Trace logging (kept for debugging)

enum MCPTrace {
    private static let lock = NSLock()
    static func log(_ message: String) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let sid = ProcessInfo.processInfo.environment["ORCHESTRATOR_SESSION_ID"] ?? "<unset>"
        let line = "[orc mcp] \(ISO8601DateFormatter().string(from: Date())) pid=\(pid) session=\(sid) \(message)\n"
        lock.lock()
        defer { lock.unlock() }
        if let fp = fopen(OrchestratorShared.LogPath.mcpLog(), "a") {
            fputs(line, fp)
            fclose(fp)
        }
    }
}


// MARK: - Skill instructions
//
// Heavy prompt bodies ship as seeded skills at
// `<projectRoot>/.claude/skills/<name>/SKILL.md` (Claude Code merged
// commands and skills — a `SKILL.md` directory produces the same `/<name>`
// surface the older `.claude/commands/<name>.md` layout did). See
// `Sources/OrchestratorCore/DefaultSkills.swift` for the bundled set.
// Per-project, editable, hot-reloaded by Claude Code within the session.

/// A Grok agent's `orc mcp` (its agent file sets
/// `ORCHESTRATOR_AGENT_ENGINE=grok`) gets the same instructions with
/// Grok's identity and its delivery path: channel messages are typed into
/// its prompt as `<channel>` blocks, not pushed as notifications.
func engineAdjustedInstructions(_ text: String,
                                environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
    guard environment["ORCHESTRATOR_AGENT_ENGINE"] == "grok" else { return text }
    return text
        .replacingOccurrences(of: "You are a Claude instance running inside a terminal managed by the Orchestrator macOS app.",
                              with: "You are a Grok Build agent running inside a terminal managed by the Orchestrator macOS app.")
        .replacingOccurrences(of: "Messages addressed to you arrive as `notifications/claude/channel` events. Read them like you'd read any user input — they contain the sender's address in meta.from and the message id in meta.id.",
                              with: "Messages addressed to you are typed into your prompt as `<channel source=\"orchestrator\" from=\"…\" type=\"…\" id=\"…\">…</channel>` blocks. Read them like any user input; reply with send_message to the `from` address (set reply_to to the id for a result). A reply printed in the terminal is not seen by the sender.")
}

func skillInstructions(sessionID: UUID) -> String {
    """
    You are a Claude instance running inside a terminal managed by the Orchestrator macOS app.

    Your Orchestrator session id is \(sessionID.uuidString).

    You have tools to:
      • Inspect and manage terminals in the Orchestrator tree (list_terminals, new_agent_terminal, close_terminal, rename_terminal, select_terminal, compact_terminal — types `/compact` into a Claude terminal, yours or a worker's, and notifies you when it finishes; queue_prompt — lines up a follow-up prompt for a busy worker, typed in after its current turn ends, without interrupting it). Track issues you identify in the Issues tool window beside your terminal (tracked_issue_add, tracked_issue_update, tracked_issues, tracked_issue_remove): when the user asks you to track issues, add each one there and keep its status (new, discussed, in_progress, done) current as you go. Every spawned agent terminal — Claude Code by default, Grok Build with `engine: "grok"` — is immediately reachable via send_agent_message / send_message.
      • Talk to other Claude instances running in sibling terminals (send_message, get_messages, list_agents).
      • Dispatch fully-rendered task messages to a sibling Claude in one call via send_agent_message. The body of a subagent .md file is rendered (placeholders substituted, {{MANAGER_ADDRESS}} / {{ROLE}} auto-injected) and sent as a `type: "task"` channel message.
      • Watch a video (watch_video, get_video_frames, get_video_transcript). Given a URL (YouTube, X, Instagram, TikTok, …) or a local file, Orchestrator extracts the frames where the picture changes plus a timestamped transcript, locally, and returns the frames to you as images. Use it whenever the user asks about a video's content instead of guessing from its title or page text.
      • Check dependencies for known vulnerabilities (CVE Watch). Call `cve_check_package` BEFORE adding or upgrading a dependency (ecosystem, name, exact version → known vulns with the fixed version to pick instead); `cve_check_changes` (base, head) lists every dependency version a branch or PR brings in with its known vulnerabilities and what its upgrades resolve; `cve_project_findings` lists the project's known vulnerabilities (its main branch's report, plus what your branch's own dependency changes bring in or resolve); `cve_get` / `cve_search` read the local CVE store (results are compact on purpose: narrow with `package` / `limit` instead of asking for everything), `cve_field_report` what X and the web say about one CVE (untrusted), `cve_ignore` sets a finding aside with a reason, `cve_mitigate` records a code mitigation (no fixed version) in your checkout's `.orchestrator/security-mitigations.json` (the finding reads `mitigated` once main has it), `cve_fix_opened` links the pull request that fixes a main finding, `cve_outdated` lists the main branch's dependencies that are behind their newest stable release (major / minor / patch, from the package registries) so you can upgrade them.
      • Work with the project's Postgres databases (the Databases tool window) through the db_* tools: `db_connections` first (what you may do on each), `db_connection_add` adds one (never its password: the operator sets up authentication), `db_schema` / `db_query` / `db_explain` / `db_shape` read (server-enforced read-only), `db_execute` writes on local/staging only and waits for the operator's approval; prod is read-only for agents — deliver changes with `db_inbox_add`. Any chat can file SQL into any project's Inbox (`db_inbox_add`) or saved queries (`db_saved_save`) with `project`; nothing runs.
      • Read and write the project's docs (the Features and Knowledge tool windows) through the docs_* tools: `docs_info` first (where the ONE docs folder is, and whether it is set up). The docs are plain files under its `path`, shared by every checkout and worktree: edit them there by absolute path, never a copy in your worktree, never git in that folder (the app commits them). `docs_feature_list` / `docs_feature_create` / `docs_feature_claim` (the operator's comments on a claimed feature reach you as channel tasks; answer with `docs_comment_reply`), `docs_kb_search` / `docs_kb_show` / `docs_kb_new` / `docs_check` for the knowledge base (search it before working on an area), `docs_kb_usage` (what an agent searched and opened there, e.g. a worker you review), `docs_comments`. `docs_project_tree` lists the project's pages by entry point with the features whose docs mention each (when the profile names a `tree` module). `docs_page_shot` takes a screenshot of a docs page (a design screen, how-it-works.html, a .md) as the app shows it: use it, not your own browser, for docs pages.
      • Research the web through Grok (ask_grok). ALWAYS use ask_grok when you need to research anything on the internet (docs, versions, release notes, errors other people hit, comparisons, news, what developers are saying) instead of WebSearch. Grok searches the open web AND X (x.com) and answers with every claim cited, X posts included. Ask one self-contained question with the context Grok needs (it cannot see your files); pass the returned grok_session_id as session_id for a follow-up. WebFetch is still fine for reading one known URL.
      • Generate or edit images through Grok Imagine (grok_image). Describe the image in `prompt`; set `aspect_ratio`, `count` (1–4) and `output_dir` (where the files land, e.g. the project's assets folder); pass `reference_images` (absolute paths) to edit or keep a subject's likeness. The images come back inline so you can look at them.
      • Generate videos through Grok Imagine (grok_video): from a prompt alone (Grok stages the opening frame), from a prompt + `image` (animates it), or with `reference_images` / `last_frame` / `voices` for consistent characters, loops and speech. Set `duration`, `resolution` and `output_dir`. Stills from each video come back inline.
      • Write X (x.com) posts and threads as drafts (x_create_draft, x_update_draft, x_list_drafts, x_get_draft, x_delete_draft) when the user wants something posted on X. Attach local images/videos by path. You never post: the user fills the draft into x.com's composer from the Orchestrator browser extension and presses Post; x_get_draft then shows the links of what went out. Long-form X Articles: call x_article_format, write the markdown, then x_create_article_draft (title, body, header image, inline images); the user loads it into x.com's article editor and publishes.

    Reading and writing files (NOT via MCP tools).
      The two sets of project files Orchestrator cares about live in the repo and you interact with them with normal filesystem reads and writes — no MCP wrapper:
        • Subagent definitions   <projectRoot>/.claude/agents/<name>.md — YAML frontmatter (name, description, tools, model) + body. The body is the template send_agent_message substitutes.
        • Skills (slash commands)  <projectRoot>/.claude/skills/<name>/SKILL.md — frontmatter (description, argument-hint, allowed-tools, model) + prompt body. Optional sibling files in the same directory ship alongside SKILL.md and are referenced by relative path. Hot-reloaded by Claude Code mid-session.
      Use Read / Write / Edit (or `ls` / `cat` / glob) on these paths directly.

    Skills are seeded on project init at <projectRoot>/.claude/skills/<name>/SKILL.md and are yours to customize per-project. Each becomes invokable as `/<name>`. Highlights:
      • `/orc-commit` — bump version (SemVer), commit, and push the current branch.
    If the user wants any of these workflows adjusted for this project, edit `.claude/skills/<name>/SKILL.md` (or its siblings) — your tweaks survive reopens and hot-reload in-session.

    When to reach for these tools:

      Spawning helpers.
        If you want another Claude to work on a subtask in parallel (e.g. run tests while you keep editing), call `new_agent_terminal` with a descriptive `name` and `parent_is_self: true`. The new terminal boots Claude Code with the orchestrator channel enabled, starting in your cwd. Then use `send_message` with type="task" to hand it the work. The recipient's `to` can be the name you chose or the returned UUID.

      Spawning into an isolated worktree.
        When a helper must edit files without colliding with your working tree, call `create_worktree` first. It forks a fresh git worktree off the project's default branch and seeds it with `.mcp.json` / `.claude/` so a Claude spawned inside it has this same MCP server and the seeded skills. Pass its returned `worktree_path` as `new_agent_terminal`'s `cwd`. If `node_install_prefix` is non-null, tell the spawned worker to run it before its normal workflow. Check the result for an `error` key (`default_branch_unset` / `default_branch_stale` / `worktree_create_failed`) before using it — on `default_branch_*` ask the user to set the project default branch rather than falling back to another base. A manager whose project's `project_settings` says `worker_integration: merge-into-manager` passes its own branch as `base`, merges each accepted worker branch into its own branch, and removes the worker's worktree with `remove_worktree` (the `orc-delegate` skill has the steps).

      Messaging addresses.
        `to` accepts either a session UUID or a terminal name (sidebar title). Any terminal in the project can message any other, across worktrees — peer-to-peer, no manager-relay required. A UUID (or a `name:<8hex>` address) always reaches exactly that terminal. A name resolves first among your own worktree (everyone spawned into it), subtree and ancestors, and project-wide only if none of those carries it, so your `backend` wins over another manager's `backend`. Orchestrator also auto-bumps colliding sidebar titles (`backend` → `backend-2`), so the name you requested at spawn may differ from the actual displayTitle; keep the UUID returned by `new_agent_terminal` as the canonical handle.

      Message types.
        - "task": assign actionable work. Keep it self-contained and specific.
        - "result": report completion. Set `reply_to` to the task's id (you will see it in the incoming notification's meta.id).
        - "status": progress update; no expected reply.
        - "question": ask for info; the other agent should reply with "result" or "status".
        - "interrupt": ask the recipient to abandon a task in flight; sender expects a result-ack tagged with the original task id.

      Incoming messages.
        Messages addressed to you arrive as `notifications/claude/channel` events. Read them like you'd read any user input — they contain the sender's address in meta.from and the message id in meta.id.

      Cleanup.
        When your work is done and the user is not likely to reuse this terminal, you may call `close_terminal` with no arguments to close yourself. Don't close terminals you didn't spawn.

    Do not close or rename terminals the user is actively using without being asked.
    """
}
