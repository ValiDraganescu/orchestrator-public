import Foundation
import OrchestratorShared

let args = Array(CommandLine.arguments.dropFirst())

func die(_ message: String, code: Int32 = 1) -> Never {
    try? FileHandle.standardError.write(contentsOf: Data("orc: \(message)\n".utf8))
    exit(code)
}

func printJSON(_ value: Any) {
    let opts: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys]
    if let data = try? JSONSerialization.data(withJSONObject: value, options: opts),
       let s = String(data: data, encoding: .utf8) {
        print(s)
    }
}

func usage() -> Never {
    let text = """
    orc — control the Orchestrator app

    usage: orc <command> [args]

    terminals:
      list                    show all terminals (JSON tree)
      new [--name N] [--parent ID | --here]
                              spawn a terminal; --here uses the current session
      new --claude|--grok [--cwd PATH] [--name N]
                              spawn a child agent terminal that boots Claude
                              Code or Grok Build; parent is the caller's
                              session. --cwd may be relative (resolved
                              against the caller's cwd)
      adopt [--agent NAME] [--model ID] [--name N] [--cwd PATH]
            [--forked-from BRANCH]
                              join the team from a terminal Orchestrator did
                              not spawn (e.g. an IDE terminal tab): registers
                              an external session with the app, then execs
                              Claude Code here. Resolves the project socket
                              from state.json when $ORCHESTRATOR_SOCKET is
                              unset (cwd must be inside an added project or
                              one of its worktrees). --forked-from BRANCH
                              sets the worktree row's "from" chip
      worktree [--base BRANCH] [--hint SLUG] [--cwd PATH]
                              create a git worktree for the project via the
                              app (fresh worktree/<slug>-<short> branch,
                              .mcp.json + .claude seeded) and print JSON:
                              worktree_path, branch, base, base_sync (a
                              code), base_sync_message, base_up_to_date,
                              node_install_prefix. Base
                              defaults to the main checkout's current
                              branch, updated from its remote first
      video check|frame|render EDIT.json …
                              the Video tab's engine: check an edit, draw
                              stills of the finished video, write its file
                              (`orc video` alone prints the details)
      close [ID]              close a terminal (defaults to current session)
      rename ID NAME          set a terminal's custom title
      queue [--to ID] [--front] [TEXT | -]
                              line up a prompt in an agent terminal's "Up
                              next" queue (default: the current session),
                              typed in after its current turn ends; `-`
                              reads TEXT from stdin. No TEXT prints the queue
      select ID               make a terminal the active/selected one
      whoami                  print the current session id from env
      session ID              internal: an agent's (Claude/Grok) SessionStart
                              hook, reports its session id (JSON on stdin)
      agent-state ID          internal: an agent's activity hooks
      agent-stop ID           internal: an agent's Stop hook (narration)
      homework ID             internal: an agent's Stop / UserPromptSubmit hook
                              (the homework check's nudge)

    channel (claude<->claude messaging):
      agents                  list all terminals with subscription state
      send TO TYPE CONTENT [--reply-to ID]
                              send a message to another terminal (by id or name)
      recv                    subscribe to the current session's inbox;
                              prints one JSON envelope per line, blocks until EOF
      messages [--session ID] [--limit N]
                              fetch recent messages for a session (default: self)

    claude code integration:
      mcp                     run an MCP stdio server (started by Claude Code
                              via .mcp.json — not typically invoked by hand).
                              Requires $ORCHESTRATOR_SOCKET (set by every
                              Orchestrator-spawned shell).

    env:
      ORCHESTRATOR_SOCKET     path to the control socket
      ORCHESTRATOR_SESSION_ID id of the terminal this shell is running in
      ORCHESTRATOR_BIN        absolute path to this binary
    """
    print(text)
    exit(0)
}

// Browser native-messaging mode. Chrome/Firefox launch us with the
// extension origin (`chrome-extension://<id>/`) or extension id
// (`name@domain.tld`) as argv[1]; stdin/stdout speak the 4-byte-prefixed
// JSON wire format. Detect this BEFORE the regular CLI parser claims the
// argument and BEFORE `OrcEnv.socketPath` is required — the browser does
// not set our env vars.
if let first = args.first {
    let isTestEcho = first == "--native-host-test-echo"
    if isTestEcho || NativeHost.looksLikeNativeMessagingArg(first) {
        let trigger = isTestEcho ? "(test-echo)" : first
        NativeHost.run(triggerArg: trigger, testEcho: isTestEcho)
        exit(0)
    }
}

guard let cmd = args.first else { usage() }
let rest = Array(args.dropFirst())

// `mcp` runs the MCP stdio server and blocks forever.
if cmd == "mcp" {
    // Diagnostic: log launch env to a fixed file only (NOT stderr) — Claude
    // Code's stdio transport appears to stall initialize delivery if the
    // child writes to stderr before it sends the first request.
    let iso = ISO8601DateFormatter().string(from: Date())
    let env = ProcessInfo.processInfo.environment
    let sid = env["ORCHESTRATOR_SESSION_ID"] ?? "<unset>"
    let parent = env["ORCHESTRATOR_PARENT_SESSION_ID"] ?? "<unset>"
    let sock = env["ORCHESTRATOR_SOCKET"] ?? "<unset>"
    let home = env["HOME"] ?? "<unset>"
    let pid = ProcessInfo.processInfo.processIdentifier
    let logLine = "[orc mcp] \(iso) pid=\(pid) session=\(sid) parent=\(parent) socket=\(sock) home=\(home) launch\n"
    let mcpLog = LogPath.mcpLog()
    if let fp = fopen(mcpLog, "a") {
        fputs(logLine, fp)
        fclose(fp)
    }

    // Per PRD FR-7: require ORCHESTRATOR_SOCKET. Fail fast with a clear
    // message — no fallback to a global default socket.
    guard let socketPath = OrcEnv.socketPath else {
        let msg = "[orc mcp] \(iso) pid=\(pid) ORCHESTRATOR_SOCKET not set — run from an Orchestrator-spawned terminal\n"
        if let fp = fopen(mcpLog, "a") { fputs(msg, fp); fclose(fp) }
        try? FileHandle.standardError.write(contentsOf: Data("orc: ORCHESTRATOR_SOCKET not set — run from an Orchestrator-spawned terminal\n".utf8))
        exit(1)
    }

    let mcpClient: Client
    do {
        mcpClient = try Client(socketPath: socketPath)
    } catch {
        let msg = "[orc mcp] \(iso) pid=\(pid) session=\(sid) cannot connect to Orchestrator at \(socketPath): \(error)\n"
        if let fp = fopen(mcpLog, "a") { fputs(msg, fp); fclose(fp) }
        exit(1)
    }
    // PRD also removes the zero-UUID tolerance: with per-project sockets,
    // the spawning shell always sets ORCHESTRATOR_SESSION_ID (Shell.swift
    // no longer has a path that omits it). If it's missing, something is
    // wrong upstream — fail loudly instead of faking a session id.
    guard let sessionID = OrcEnv.currentSessionID else {
        let msg = "[orc mcp] \(iso) pid=\(pid) ORCHESTRATOR_SESSION_ID not set — run from an Orchestrator-spawned terminal\n"
        if let fp = fopen(mcpLog, "a") { fputs(msg, fp); fclose(fp) }
        try? FileHandle.standardError.write(contentsOf: Data("orc: ORCHESTRATOR_SESSION_ID not set — run from an Orchestrator-spawned terminal\n".utf8))
        exit(1)
    }
    let server = MCPServer(client: mcpClient, sessionID: sessionID)
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        do {
            try await server.run()
        } catch {
            let msg = "[orc mcp] server run failed: \(error)\n"
            if let fp = fopen(mcpLog, "a") { fputs(msg, fp); fclose(fp) }
        }
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

// `session` with an empty UUID arg means the SessionStart hook fired in a
// non-Orchestrator shell (ORCHESTRATOR_SESSION_ID was unset, so the shell
// expanded "$ORCHESTRATOR_SESSION_ID" to ""). Exit silently before we try
// to connect to the control socket — an agent run outside the app should
// never see a hook error or socket-connect failure.
if cmd == "session", (rest.first ?? "").isEmpty {
    exit(0)
}

// Same silent-exit contract for the Stop hook.
if cmd == "agent-stop", (rest.first ?? "").isEmpty {
    exit(0)
}

// `agent-stop` is best-effort by design (see PRD: narration failures never
// surface in the UI, never block the agent's next turn). When the arg is
// present we still branch into the handler below, which writes diagnostics
// to a dedicated log and exits 0 on every failure path.
if cmd == "agent-stop" {
    runAgentStop(rest)
    exit(0)
}

// The homework check's hook: prints a reply only when the app sends a nudge;
// silent and exit 0 otherwise (empty id = an agent outside Orchestrator).
if cmd == "homework" {
    runHomework(rest)
    exit(0)
}

// Activity hooks: same best-effort contract as `agent-stop` (empty id =
// an agent outside Orchestrator → silent exit inside the handler).
if cmd == "agent-state" {
    runAgentState(rest)
    exit(0)
}

// `adopt` runs from terminals Orchestrator did NOT spawn (IDE tabs, plain
// Terminal.app), so it must branch BEFORE the ORCHESTRATOR_SOCKET guard —
// it resolves the socket itself from state.json when the env var is absent.
if cmd == "adopt" {
    Adopt.run(rest)
}
// Same reason: the IDEA plugin runs it from a plain IDE terminal context.
if cmd == "worktree" {
    WorktreeCommand.run(rest)
}
// The Video tab's engine needs no app: the video agent's tools call it.
if cmd == "video" {
    VideoCommand.run(rest)
}

guard let cliSocketPath = OrcEnv.socketPath else {
    die("ORCHESTRATOR_SOCKET not set — run from an Orchestrator-spawned terminal")
}
let client: Client
do {
    client = try Client(socketPath: cliSocketPath)
} catch {
    die("cannot connect to Orchestrator at \(cliSocketPath): \(error)")
}

func respond(_ req: Request) -> Response {
    do { return try client.request(req) }
    catch { die("request failed: \(error)") }
}

switch cmd {
case "list":
    let r = respond(Request(cmd: "list_terminals"))
    if !r.ok { die(r.error ?? "unknown error") }
    if let value = r.result?.value { printJSON(value) }

case "new":
    var name: String?
    var parent: UUID?
    var engine: String?
    var cwdArg: String?
    var i = 0
    while i < rest.count {
        switch rest[i] {
        case "--name":
            i += 1
            guard i < rest.count else { die("--name requires a value") }
            name = rest[i]
        case "--parent":
            i += 1
            guard i < rest.count, let id = UUID(uuidString: rest[i]) else { die("--parent requires a UUID") }
            parent = id
        case "--here":
            guard let id = OrcEnv.currentSessionID else { die("--here requires $ORCHESTRATOR_SESSION_ID") }
            parent = id
        case "--claude":
            engine = "claude"
        case "--grok":
            engine = "grok"
        case "--cwd":
            i += 1
            guard i < rest.count else { die("--cwd requires a value") }
            cwdArg = rest[i]
        default:
            die("unknown arg: \(rest[i])")
        }
        i += 1
    }
    if let engine {
        // Agent terminals are always children of the caller. Parent defaults
        // to $ORCHESTRATOR_SESSION_ID when `--parent` / `--here` are absent.
        let callerID = parent ?? OrcEnv.currentSessionID
        guard let callerID else { die("--\(engine) requires $ORCHESTRATOR_SESSION_ID or --parent") }
        var argsDict: [String: AnyCodable] = [
            "parent": AnyCodable(callerID.uuidString),
            "engine": AnyCodable(engine),
        ]
        if let cwdArg { argsDict["cwd"] = AnyCodable(cwdArg) }
        if let name { argsDict["name"] = AnyCodable(name) }
        let r = respond(Request(cmd: "new_agent_terminal", args: argsDict))
        if !r.ok { die(r.error ?? "unknown error") }
        if let value = r.result?.value { printJSON(value) }
    } else {
        var argsDict: [String: AnyCodable] = [:]
        if let parent { argsDict["parent"] = AnyCodable(parent.uuidString) }
        if let name { argsDict["name"] = AnyCodable(name) }
        let r = respond(Request(cmd: "new_terminal", args: argsDict))
        if !r.ok { die(r.error ?? "unknown error") }
        if let value = r.result?.value { printJSON(value) }
    }

case "session":
    // SessionStart hook of an agent terminal — Claude Code's or Grok
    // Build's, which both read our `.claude/settings.local.json`. When an
    // agent runs outside an Orchestrator terminal, ORCHESTRATOR_SESSION_ID
    // is unset and the shell expands it to an empty string — exit 0
    // silently so the user never sees a hook error.
    let first = rest.first ?? ""
    if first.isEmpty {
        exit(0)
    }
    guard let terminalID = UUID(uuidString: first) else {
        die("usage: orc session TERMINAL_UUID (reads the SessionStart hook payload on stdin)")
    }
    let stdinData = FileHandle.standardInput.readDataToEndOfFile()
    guard let payload = HookPayload(data: stdinData) else {
        die("session: could not parse JSON payload from stdin")
    }
    guard let agentSessionID = payload.string("session_id") else {
        die("session: payload missing session_id")
    }
    var sessionArgs: [String: AnyCodable] = [
        "terminal_id": AnyCodable(terminalID.uuidString),
        "agent_session_id": AnyCodable(agentSessionID),
        "engine": AnyCodable(payload.engine),
    ]
    // Claude: startup / resume / clear / compact; Grok: new / resume / …
    // `compact` completes a `compact_terminal` request (the server
    // notifies the requester).
    if let source = payload.string("source") {
        sessionArgs["source"] = AnyCodable(source)
    }
    let r = respond(Request(cmd: "set_agent_session", args: sessionArgs))
    if !r.ok { die(r.error ?? "set_agent_session failed") }

case "close":
    let id: UUID
    if let first = rest.first, let u = UUID(uuidString: first) {
        id = u
    } else if let sid = OrcEnv.currentSessionID {
        id = sid
    } else {
        die("close requires an id or $ORCHESTRATOR_SESSION_ID")
    }
    let r = respond(Request(cmd: "close_terminal", args: ["id": AnyCodable(id.uuidString)]))
    if !r.ok { die(r.error ?? "unknown error") }

case "rename":
    guard rest.count >= 2, let id = UUID(uuidString: rest[0]) else {
        die("usage: orc rename ID NAME")
    }
    let name = rest.dropFirst().joined(separator: " ")
    let r = respond(Request(cmd: "rename_terminal", args: [
        "id": AnyCodable(id.uuidString),
        "name": AnyCodable(name),
    ]))
    if !r.ok { die(r.error ?? "unknown error") }

case "queue":
    var queueArgs: [String: AnyCodable] = [:]
    if let sid = OrcEnv.currentSessionID { queueArgs["from"] = AnyCodable(sid.uuidString) }
    var words: [String] = []
    var i = 0
    while i < rest.count {
        switch rest[i] {
        case "--to":
            guard i + 1 < rest.count else { die("usage: orc queue [--to ID] [--front] [TEXT | -]") }
            queueArgs["id"] = AnyCodable(rest[i + 1])
            i += 1
        case "--front":
            queueArgs["position"] = AnyCodable("front")
        default:
            words.append(rest[i])
        }
        i += 1
    }
    if words == ["-"] {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        queueArgs["text"] = AnyCodable(String(decoding: data, as: UTF8.self))
    } else if !words.isEmpty {
        queueArgs["text"] = AnyCodable(words.joined(separator: " "))
    }
    if queueArgs["from"] == nil, queueArgs["id"] == nil {
        die("queue needs --to ID outside an Orchestrator terminal")
    }
    let r = respond(Request(cmd: "queue_prompt", args: queueArgs))
    if !r.ok { die(r.error ?? "unknown error") }
    if let value = r.result?.value { printJSON(value) }

case "select":
    guard let first = rest.first, let id = UUID(uuidString: first) else {
        die("usage: orc select ID")
    }
    let r = respond(Request(cmd: "select_terminal", args: ["id": AnyCodable(id.uuidString)]))
    if !r.ok { die(r.error ?? "unknown error") }

case "whoami":
    if let id = OrcEnv.currentSessionID { print(id.uuidString) }
    else { die("no $ORCHESTRATOR_SESSION_ID") }

case "agents":
    let r = respond(Request(cmd: "list_agents"))
    if !r.ok { die(r.error ?? "unknown error") }
    if let value = r.result?.value { printJSON(value) }

case "send":
    guard rest.count >= 3 else { die("usage: orc send TO TYPE CONTENT [--reply-to ID]") }
    let to = rest[0]
    let type = rest[1]
    var content = rest[2]
    var replyTo: String?
    var i = 3
    while i < rest.count {
        switch rest[i] {
        case "--reply-to":
            i += 1
            guard i < rest.count else { die("--reply-to requires a value") }
            replyTo = rest[i]
        default:
            content += " " + rest[i]
        }
        i += 1
    }
    var args: [String: AnyCodable] = [
        "to": AnyCodable(to),
        "type": AnyCodable(type),
        "content": AnyCodable(content),
    ]
    if let replyTo { args["reply_to"] = AnyCodable(replyTo) }
    if let id = OrcEnv.currentSessionID { args["from"] = AnyCodable(id.uuidString) }
    let r = respond(Request(cmd: "send_message", args: args))
    if !r.ok { die(r.error ?? "unknown error") }
    if let value = r.result?.value { printJSON(value) }

case "recv":
    guard let id = OrcEnv.currentSessionID else { die("recv requires $ORCHESTRATOR_SESSION_ID") }
    let subReq = Request(cmd: "subscribe", args: ["session_id": AnyCodable(id.uuidString)])
    let r = respond(subReq)
    if !r.ok { die(r.error ?? "subscribe failed") }
    // From here on, read events (one JSON per line) until EOF.
    do {
        try client.streamLines { line in
            if let s = String(data: line, encoding: .utf8) { print(s) }
            fflush(stdout)
            return true
        }
    } catch {
        die("stream error: \(error)")
    }

case "messages":
    var sessionID: UUID? = OrcEnv.currentSessionID
    var limit = 20
    var i = 0
    while i < rest.count {
        switch rest[i] {
        case "--session":
            i += 1
            guard i < rest.count, let u = UUID(uuidString: rest[i]) else { die("--session requires UUID") }
            sessionID = u
        case "--limit":
            i += 1
            guard i < rest.count, let n = Int(rest[i]) else { die("--limit requires int") }
            limit = n
        default:
            die("unknown arg: \(rest[i])")
        }
        i += 1
    }
    guard let sessionID else { die("messages requires --session or $ORCHESTRATOR_SESSION_ID") }
    let r = respond(Request(cmd: "get_messages", args: [
        "session_id": AnyCodable(sessionID.uuidString),
        "limit": AnyCodable(limit),
    ]))
    if !r.ok { die(r.error ?? "unknown error") }
    if let value = r.result?.value { printJSON(value) }

case "-h", "--help", "help":
    usage()

default:
    die("unknown command: \(cmd) (try 'orc help')")
}
