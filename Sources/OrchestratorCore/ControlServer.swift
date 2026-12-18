import AppKit
import CoreGraphics
import Darwin
import Foundation
import OrchestratorShared

/// Pluggable handlers for the three `password_*` extension commands. The
/// password vault types live in `OrchestratorPasswordManager`
/// (`PasswordManagerViewModel`, `PasswordEntry`, …); the app builds this
/// struct at startup and installs it on the ControlServer so Core stays
/// decoupled from the password model layer.
public struct PasswordCommandHandlers {
    public let search: @MainActor (Request) async throws -> AnyCodable?
    public let fill: @MainActor (Request) async throws -> AnyCodable?
    public let save: @MainActor (Request) async throws -> AnyCodable?

    public init(
        search: @escaping @MainActor (Request) async throws -> AnyCodable?,
        fill: @escaping @MainActor (Request) async throws -> AnyCodable?,
        save: @escaping @MainActor (Request) async throws -> AnyCodable?
    ) {
        self.search = search
        self.fill = fill
        self.save = save
    }
}

/// What a command handler outside Core needs to know about the caller:
/// the connection's project and, when the caller is an agent terminal
/// that identified itself (`session_id` in the args, added by `orc mcp`),
/// its session.
public struct CommandContext: Sendable {
    public let projectID: UUID
    public let sessionID: UUID?
    public init(projectID: UUID, sessionID: UUID?) {
        self.projectID = projectID
        self.sessionID = sessionID
    }
}

/// Pull request review commands (`pr_*`), implemented in
/// `OrchestratorPullRequests` and installed by the app. Same seam as
/// `KnowledgeCommandHandlers`, plus the caller context.
public struct PullRequestCommandHandlers {
    public typealias Handler = @MainActor (Request, CommandContext) async throws -> AnyCodable?
    public let context: Handler
    public let listFindings: Handler
    public let addFinding: Handler
    public let updateFinding: Handler
    public let deleteFinding: Handler
    public let instructions: Handler

    public init(context: @escaping Handler, listFindings: @escaping Handler, addFinding: @escaping Handler, updateFinding: @escaping Handler, deleteFinding: @escaping Handler, instructions: @escaping Handler) {
        self.context = context
        self.listFindings = listFindings
        self.addFinding = addFinding
        self.updateFinding = updateFinding
        self.deleteFinding = deleteFinding
        self.instructions = instructions
    }
}

/// CVE Watch commands (`cve_*`), implemented in `OrchestratorSecurity`
/// and installed by the app. Same seam as `PullRequestCommandHandlers`:
/// Core never imports the feature target, it only forwards the request
/// and the caller context.
public struct SecurityCommandHandlers {
    public typealias Handler = @MainActor (Request, CommandContext) async throws -> AnyCodable?
    public let projectFindings: Handler
    public let get: Handler
    public let search: Handler
    public let checkPackage: Handler
    public let checkChanges: Handler
    public let fieldReport: Handler
    public let ignore: Handler
    public let mitigate: Handler
    public let fixOpened: Handler
    /// `cve_outdated`: the main branch's dependencies behind their newest
    /// release. nil → the command answers "not available".
    public let outdated: Handler?

    public static let commands: Set<String> = [
        "cve_project_findings", "cve_get", "cve_search", "cve_check_package", "cve_check_changes", "cve_field_report", "cve_ignore",
        "cve_mitigate", "cve_fix_opened", "cve_outdated",
    ]

    public init(projectFindings: @escaping Handler, get: @escaping Handler, search: @escaping Handler,
                checkPackage: @escaping Handler, checkChanges: @escaping Handler, fieldReport: @escaping Handler, ignore: @escaping Handler,
                mitigate: @escaping Handler, fixOpened: @escaping Handler, outdated: Handler? = nil) {
        self.projectFindings = projectFindings
        self.get = get
        self.search = search
        self.checkPackage = checkPackage
        self.checkChanges = checkChanges
        self.fieldReport = fieldReport
        self.ignore = ignore
        self.mitigate = mitigate
        self.fixOpened = fixOpened
        self.outdated = outdated
    }
}

/// The Databases tool window commands (`db_*`), implemented in
/// `OrchestratorDatabases` and installed by the app. One closure for every
/// command of `commands`: Core only forwards the request and the caller
/// context, so new `db_*` commands never touch Core.
public struct DatabaseCommandHandlers {
    public typealias Handler = @MainActor (Request, CommandContext) async throws -> AnyCodable?
    public let commands: Set<String>
    public let handle: Handler

    public init(commands: Set<String>, handle: @escaping Handler) {
        self.commands = commands
        self.handle = handle
    }
}

/// Owns one AF_UNIX listener per `RootProject`. A `ClientConnection` accepted
/// on project P's listener carries project context P for its entire lifetime;
/// every command handler filters by that context.
///
/// See `Sources/OrchestratorShared/Protocol.swift` for the invariant.
public final class ControlServer {
    public let store: TerminalStore
    public let subagentStore: SubagentStore
    public let runConfigStore: RunConfigStore
    public let broker: Broker
    /// Installed by `OrchestratorApp` after construction. Nil → the three
    /// `password_*` commands return a not-implemented error.
    public var passwordHandlers: PasswordCommandHandlers?

    /// App-owned channel inboxes that are not terminals: `projectID →
    /// label → inbox UUID`. Pull request review registers one per project so
    /// the reviewer can address it (`pr-review` / `pr-review:<8hex>`) exactly
    /// like a manager session; messages land in `Broker` under the inbox id
    /// and the owner polls them. Nothing subscribes to a virtual inbox.
    public var virtualInboxes: [UUID: [String: UUID]] = [:]
    /// Installed by `OrchestratorApp`. Nil → the `pr_*` commands return a
    /// not-implemented error.
    public var pullRequestHandlers: PullRequestCommandHandlers?
    /// Installed by `OrchestratorApp`. Nil → the `cve_*` commands return a
    /// not-implemented error.
    public var securityHandlers: SecurityCommandHandlers?
    /// Installed by `OrchestratorApp`. Nil → the `db_*` commands return a
    /// not-implemented error.
    public var databaseHandlers: DatabaseCommandHandlers?
    /// Installed by `OrchestratorApp` (`ProjectDocsWiring`). Nil → the
    /// `docs_*` commands return a not-implemented error.
    public var projectDocsHandlers: DatabaseCommandHandlers?
    /// Installed by `OrchestratorApp` (`ProjectDocsWiring`): every finished tool
    /// call of an agent terminal (`agent_state`, PostToolUse), after the session
    /// check. Runs on main once per tool call: it may read and enqueue, nothing more.
    public var toolUseObserver: (@MainActor (_ project: UUID, _ session: UUID, _ event: AgentStateEvent) -> Void)?
    /// Installed by `OrchestratorApp` (`ProjectDocsWiring`): every SessionStart hook of an
    /// agent terminal (`set_agent_session`) with its `source` as the engine sent it (Claude
    /// Code: startup / resume / clear / compact; Grok Build: new / load). Enqueue only.
    public var agentSessionObserver: (@MainActor (_ project: UUID, _ terminal: UUID, _ source: String?) -> Void)?
    /// Installed by `OrchestratorApp` (`ProjectDocsWiring`): the homework check of one
    /// `homework_check` (`orc homework`). Runs off main; returns the nudge, nil for nothing to say.
    public var homeworkChecker: (@Sendable (HomeworkCheckCall) async -> String?)?
    /// The `doctor` command: runs `DoctorRegistry` and returns the report
    /// (global, not project-scoped). Installed by `OrchestratorApp`.
    public var doctorHandler: ((Request) async throws -> AnyCodable?)?
    /// `youtube_download` / `youtube_download_status` / `youtube_library`: the browser
    /// extension's YouTube buttons start a download in the Audio tab and
    /// follow it. Installed by `OrchestratorApp` (`YouTubeDownloadCommands`).
    public var youTubeDownloadHandler: ((Request) async throws -> AnyCodable?)?
    /// Installed by `OrchestratorApp` (`WorktreeControlWiring`): `remove_worktree`
    /// closes the worktree's terminals, runs and language servers and waits for
    /// their processes (`WorktreeActions.stopWork`) before it deletes the folder.
    public var stopWorktreeWork: (@MainActor (WorktreeCleanupTarget) async -> Void)?
    /// Installed with `stopWorktreeWork`: after `remove_worktree` took the
    /// worktree away, the project's lists and the picker's scope catch up
    /// (`WorktreeActions.finish`).
    public var worktreeRemoved: (@MainActor (WorktreeCleanupTarget) -> Void)?
    /// X drafts (`XDrafts/`). Opened lazily at the default App Support
    /// path; tests install a throwaway store.
    public lazy var xDraftStore: XDraftStore? = try? XDraftStore.openDefault()
    private let queue = DispatchQueue(label: "orchestrator.control", qos: .userInitiated)

    /// One `Listener` per open project. Keyed on project id.
    @MainActor private var listeners: [UUID: Listener] = [:]

    /// All live connections across all projects. Each connection remembers
    /// the project it was accepted on — look at `ClientConnection.projectID`,
    /// never read project context from the request payload.
    @MainActor var connections: [ObjectIdentifier: ClientConnection] = [:]

    /// Subscriptions, partitioned by project. Outer key = projectID, inner
    /// key = sessionID. A connection can only subscribe to sessions in its
    /// own project (enforced in `subscribe` handler).
    @MainActor var subscriptions: [UUID: [UUID: Set<ObjectIdentifier>]] = [:]

    /// What each subscribed connection told us at `subscribe` — which one
    /// is the session's live listener (`ControlServer+Delivery`).
    @MainActor var subscribers: [ObjectIdentifier: ChannelSubscriber] = [:]
    @MainActor var subscriberSeq = 0

    /// Liveness sweep for externally-hosted sessions — see
    /// `startExternalSessionReaper()`.
    @MainActor private var externalReaperTimer: Timer?

    /// Outstanding `compact_terminal` requests awaiting their target's
    /// `SessionStart(source: compact)` — see `ClaudeCompaction`.
    @MainActor let compactions = CompactionLedger()

    /// Advisory returned in `create_agent_md` / `update_agent_md` /
    /// `delete_agent_md` responses. The on-disk change is immediately visible
    /// to Orchestrator's sidebar, but a running Claude Code session caches
    /// its agent list at startup and won't pick up the new/modified/removed
    /// definition until it re-initializes. The caller can spawn a fresh
    /// `new_agent_terminal` if it needs to use the agent right now.
    public static let subagentReloadNote =
        "Subagent file written. The Orchestrator sidebar updates immediately, but Claude Code only loads agents at session start — spawn a new terminal (new_agent_terminal) to use this agent, or ask the user to restart Claude Code in an existing one."

    public init(
        store: TerminalStore,
        subagentStore: SubagentStore,
        runConfigStore: RunConfigStore,
        broker: Broker
    ) {
        self.store = store
        self.subagentStore = subagentStore
        self.runConfigStore = runConfigStore
        self.broker = broker
    }

    /// Whether any connection is currently subscribed to this session's
    /// inbox. Only used by the Team view — looks at the session's project
    /// partition.
    @MainActor
    public func hasSubscriber(_ sessionID: UUID) -> Bool {
        guard let projectID = store.findSession(sessionID)?.projectID else { return false }
        return !(subscriptions[projectID]?[sessionID]?.isEmpty ?? true)
    }

    /// Wire this server as the store's listener hook — open a listener for
    /// every root that already exists, and for every root that gets added
    /// later.
    @MainActor
    public func start() {
        for root in store.roots {
            open(projectID: root.id, socketPath: root.controlSocketPath)
            subagentStore.startWatching(projectID: root.id, projectRoot: root.cwd)
            runConfigStore.startWatching(projectID: root.id, projectRoot: root.cwd)
        }
        // The assistant root lives outside `roots` but is a full control-
        // plane citizen (own socket, channel scoping by its project id).
        // A first-visit creation after launch arrives via `onRootAdded`
        // below, same as a picker-added project.
        for home in store.appHomeRoots {
            open(projectID: home.id, socketPath: home.controlSocketPath)
            subagentStore.startWatching(projectID: home.id, projectRoot: home.cwd)
            runConfigStore.startWatching(projectID: home.id, projectRoot: home.cwd)
        }
        store.onRootAdded = { [weak self] root in
            guard let self else { return }
            self.open(projectID: root.id, socketPath: root.controlSocketPath)
            self.subagentStore.startWatching(projectID: root.id, projectRoot: root.cwd)
            self.runConfigStore.startWatching(projectID: root.id, projectRoot: root.cwd)
        }
        store.onRootRemoved = { [weak self] projectID in
            guard let self else { return }
            self.close(projectID: projectID)
            self.subagentStore.stopWatching(projectID: projectID)
            self.runConfigStore.stopWatching(projectID: projectID)
        }
        startExternalSessionReaper()
    }

    // MARK: - External-session lifecycle

    /// Periodic liveness sweep for externally-hosted sessions (adopted via
    /// `adopt_external_session`). Their true lifecycle signal is process
    /// death, NOT subscriber count — Claude Code can drop and reopen its
    /// MCP connection mid-session, so reaping on last-unsubscribe would
    /// SIGTERM a live worker during a reconnect gap. `kill(pid, 0)` with
    /// ESRCH is the unambiguous "host process is gone" check; the sweep
    /// runs every 15s, and `cleanup(_:)` triggers an immediate pass so a
    /// closed IDE tab (connection drop + dead process) reaps fast.
    @MainActor
    private func startExternalSessionReaper() {
        guard externalReaperTimer == nil else { return }
        let box = WeakServerBox(self)
        let timer = Timer(timeInterval: 15, repeats: true) { _ in
            Task { @MainActor in box.server?.reapDeadExternalSessions() }
        }
        RunLoop.main.add(timer, forMode: .common)
        externalReaperTimer = timer
    }

    /// Internal (not private) so tests can drive a sweep deterministically
    /// instead of waiting on the 15s timer.
    @MainActor
    func reapDeadExternalSessions() {
        for root in store.roots {
            // External sessions are always direct children of a root
            // (adopt_external_session only adds at root level).
            for s in root.children where s.isExternal {
                guard let pid = s.externalHostPid else { continue }
                if kill(pid, 0) != 0 && errno == ESRCH {
                    if s.worktreePath != nil {
                        // Keep worktree-bearing workers (IDEA "in Worktree"
                        // spawns) as paused in-app sessions — the row is the
                        // only Merge & Cleanup handle for that worktree.
                        Log.info("ControlServer: detaching external worktree session \(s.id) (pid \(pid) gone)")
                        s.detachExternalHost()
                        store.scheduleSave()
                        continue
                    }
                    Log.info("ControlServer: reaping dead external session \(s.id) (pid \(pid) gone)")
                    // Clear the pid first so remove → terminate doesn't
                    // signal a possibly-recycled pid.
                    s.externalHostPid = nil
                    // Still `.claude` kind but no longer external — remove
                    // via the normal path (unsubscribes, tree cleanup).
                    store.remove(s)
                }
            }
        }
    }

    // MARK: - Listener lifecycle

    @MainActor
    private func open(projectID: UUID, socketPath: String) {
        guard listeners[projectID] == nil else { return }
        let listener = Listener(projectID: projectID, socketPath: socketPath, queue: queue)
        listener.onAccept = { [weak self] fd in
            self?.acceptOne(fd: fd, projectID: projectID)
        }
        if listener.start() {
            listeners[projectID] = listener
            Log.info("ControlServer: opened listener for project \(projectID) at \(socketPath)")
        }
    }

    @MainActor
    private func close(projectID: UUID) {
        guard let listener = listeners.removeValue(forKey: projectID) else { return }
        listener.stop()
        // Drop subscriptions and connections attached to this project.
        // Clients accepted on this listener are already doomed (socket was
        // unlinked); this cleans up our bookkeeping.
        let keys = connections.filter { $0.value.projectID == projectID }.map(\.key)
        for key in keys {
            if let conn = connections.removeValue(forKey: key) {
                conn.closeForcefully()
            }
        }
        subscriptions[projectID] = nil
        refreshPresence()
        Log.info("ControlServer: closed listener for project \(projectID)")
    }

    private func acceptOne(fd: Int32, projectID: UUID) {
        let connection = ClientConnection(fd: fd, queue: queue, projectID: projectID)
        connection.onLine = { [weak self, weak connection] line in
            guard let self, let connection else { return }
            self.dispatch(line: line, on: connection)
        }
        connection.onClose = { [weak self, weak connection] in
            guard let self, let connection else { return }
            Task { @MainActor in self.cleanup(connection) }
        }
        Task { @MainActor in
            self.connections[ObjectIdentifier(connection)] = connection
        }
        connection.start()
    }

    @MainActor
    private func cleanup(_ connection: ClientConnection) {
        let key = ObjectIdentifier(connection)
        connections.removeValue(forKey: key)
        subscribers.removeValue(forKey: key)
        let projectID = connection.projectID
        if var projectSubs = subscriptions[projectID] {
            for (session, set) in projectSubs {
                var s = set
                if s.remove(key) != nil {
                    projectSubs[session] = s.isEmpty ? nil : s
                }
            }
            subscriptions[projectID] = projectSubs.isEmpty ? nil : projectSubs
        }
        refreshPresence()
        // A dropped connection is often the tail end of an IDE tab closing —
        // sweep now so a dead external session's row disappears immediately
        // instead of waiting for the next 15s timer tick.
        reapDeadExternalSessions()
    }

    /// Sync `broker.runningAgentIDs` with the current subscription map. A
    /// session is "running" (for the Team view's purposes) iff at least one
    /// client connection is subscribed to its inbox.
    @MainActor
    private func refreshPresence() {
        var ids = Set<UUID>()
        for (_, perSession) in subscriptions {
            for (sessionID, set) in perSession where !set.isEmpty {
                ids.insert(sessionID)
            }
        }
        broker.setRunningAgents(ids)
    }

    private func dispatch(line: Data, on connection: ClientConnection) {
        let req: Request
        do {
            req = try JSONDecoder().decode(Request.self, from: line)
        } catch {
            connection.writeResponse(Response(id: "", ok: false, error: "parse: \(error)"))
            return
        }
        let received = ProcessInfo.processInfo.systemUptime
        // The homework check answers off main (`ControlServer+Homework.swift`).
        if req.cmd == "homework_check" {
            Task { @MainActor in self.dispatchHomeworkCheck(req, on: connection, received: received) }
            return
        }
        Task { @MainActor in
            // How long the request waited for main (main-thread pressure),
            // then how long it took (may include awaits, not all on main).
            let started = ProcessInfo.processInfo.systemUptime
            PerfTrace.record("cmd.main-wait", ms: (started - received) * 1000, warnMs: 250, detail: req.cmd)
            defer {
                PerfTrace.record("cmd.\(req.cmd)", ms: (ProcessInfo.processInfo.systemUptime - started) * 1000, warnMs: 2000)
            }
            do {
                let result = try await self.execute(req, connection: connection)
                connection.writeResponse(Response(id: req.id, ok: true, result: result))
            } catch let cmdError as CommandError {
                connection.writeResponse(Response(id: req.id, ok: false, error: cmdError.message))
            } catch {
                connection.writeResponse(Response(id: req.id, ok: false, error: "\(error)"))
            }
        }
    }

    // MARK: - Commands

    @MainActor
    private func execute(_ req: Request, connection: ClientConnection) async throws -> AnyCodable? {
        let projectID = connection.projectID
        switch req.cmd {
        case "list_terminals":
            return AnyCodable(["sessions": snapshot(projectID: projectID)])

        case "new_terminal":
            guard let parentString = req.args?["parent"]?.string, !parentString.isEmpty else {
                throw CommandError("new_terminal requires a parent: roots must be created via the app's folder picker")
            }
            guard let parentID = UUID(uuidString: parentString) else {
                throw CommandError("parent must be a UUID")
            }
            let name = req.args?["name"]?.string

            // MCP-initiated creation — don't steal the user's current
            // selection. A Claude agent spawning a worker shouldn't yank
            // the user out of the terminal they're working in.
            let session: TerminalSession
            if let rootParent = store.findRoot(parentID) {
                try requireSameProject(rootParent.id, projectID: projectID, context: "parent")
                session = store.addChild(ofRoot: rootParent, autoSelect: false)
            } else if let sessionParent = findInProject(parentID, projectID: projectID) {
                session = store.addChild(of: sessionParent, autoSelect: false)
            } else {
                throw CommandError("parent not found in current project")
            }
            if let name, !name.isEmpty {
                session.setCustomTitle(name)
                store.scheduleSave()
            }
            return AnyCodable(sessionDict(session))

        case "new_agent_terminal":
            guard let parentStr = req.args?["parent"]?.string,
                  let parentID = UUID(uuidString: parentStr) else {
                throw CommandError("parent required (caller session id)")
            }
            let fm = FileManager.default
            let rootParent: RootProject? = {
                guard let r = store.findRoot(parentID) else { return nil }
                return r.id == projectID ? r : nil
            }()
            let sessionParent = rootParent == nil ? findInProject(parentID, projectID: projectID) : nil
            guard rootParent != nil || sessionParent != nil else {
                throw CommandError("parent not found in current project")
            }
            let parentCwd: String = rootParent?.cwd ?? sessionParent?.cwd ?? fm.homeDirectoryForCurrentUser.path

            let cwd: String
            if let explicit = req.args?["cwd"]?.string, !explicit.isEmpty {
                let resolved: String
                if explicit.hasPrefix("/") {
                    resolved = explicit
                } else {
                    resolved = URL(fileURLWithPath: explicit, relativeTo: URL(fileURLWithPath: parentCwd)).standardizedFileURL.path
                }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: resolved, isDirectory: &isDir), isDir.boolValue else {
                    throw CommandError("cwd does not exist or is not a directory: \(resolved)")
                }
                cwd = resolved
            } else {
                cwd = parentCwd
            }
            let name = req.args?["name"]?.string
            // Optional Claude Code subagent identity. When non-empty, the
            // claude spawn passes `--agent <name>` so the boot reads
            // `<projectRoot>/.claude/agents/<name>.md` and applies the
            // frontmatter contract (tools whitelist excludes MCP, model,
            // mcpServers, etc.). We validate the file exists upfront so a
            // typo surfaces here rather than as a confused default-identity
            // Claude that has no idea why it's getting agent-shaped task
            // messages.
            let agent = req.args?["agent"]?.string
            if let agent, !agent.isEmpty {
                let projectRoot = store.findRoot(projectID)?.cwd ?? fm.homeDirectoryForCurrentUser.path
                let agentPath = (projectRoot as NSString)
                    .appendingPathComponent(".claude/agents/\(agent).md")
                guard fm.fileExists(atPath: agentPath) else {
                    throw CommandError("agent not found: .claude/agents/\(agent).md (project root: \(projectRoot))")
                }
            }
            let agentForSpawn: String? = (agent?.isEmpty == false) ? agent : nil
            // Optional per-terminal Claude model override (e.g. "opus",
            // "sonnet", "haiku", or a full model id). Passed straight through
            // to `claude --model <id>` at boot; no validation here — Claude
            // Code resolves/rejects the id itself, and a bad id surfaces in
            // the terminal rather than silently picking a default.
            let model = req.args?["model"]?.string
            let modelForSpawn: String? = (model?.isEmpty == false) ? model : nil
            // Optional effort level, passed through to `claude --effort`.
            let effort = req.args?["effort"]?.string
            let effortForSpawn: String? = (effort?.isEmpty == false) ? effort : nil
            // Which CLI boots: `claude` (default) or `grok`.
            let engineRaw = req.args?["engine"]?.string ?? AgentEngine.claude.rawValue
            guard let engine = AgentEngine(rawValue: engineRaw.lowercased()) else {
                throw CommandError("engine must be one of: \(AgentEngine.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            guard engine.resolveBinary() != nil else {
                throw CommandError("\(engine.label) is not installed (no `\(engine.rawValue)` binary found)")
            }
            // MCP-initiated — don't auto-select. See note in new_terminal.
            let session: TerminalSession
            if let rootParent {
                session = store.addClaudeChild(ofRoot: rootParent, initialCwd: cwd, customTitle: name, agent: agentForSpawn, model: modelForSpawn, effort: effortForSpawn, engine: engine, autoSelect: false)
            } else if let sessionParent {
                session = store.addClaudeChild(of: sessionParent, initialCwd: cwd, customTitle: name, agent: agentForSpawn, model: modelForSpawn, effort: effortForSpawn, engine: engine, autoSelect: false)
            } else {
                throw CommandError("parent not found in current project")
            }
            // Recover worktree identity for the MCP spawn path. The manual
            // "New Worktree Claude Code Terminal…" flow stamps these at
            // creation (addWorktreeClaudeChild); the Foreman's
            // create_worktree + new_agent_terminal(cwd:) pair does not, so
            // the row would render as a plain terminal — no branch subtitle,
            // no Merge & Cleanup menu. When the resolved cwd is a linked
            // worktree, stamp path + branch so the sidebar shows it as one.
            // worktreeForkedFrom is intentionally left nil — git records no
            // fork base, and it's only the "from X" chip (cosmetic).
            if Worktrees.isLinkedWorktree(cwd) {
                // The worktree root, not the cwd: an agent opened in a
                // subfolder still belongs to (and groups under) the worktree.
                session.worktreePath = Worktrees.topLevel(cwd) ?? cwd
                session.worktreeBranch = Worktrees.currentBranch(repoPath: cwd)
                store.findRoot(projectID)?.assignMissingWorktreeColors()
                // Spawned by an agent: that agent's checkout owns the worktree
                // (unless `create_worktree` already recorded who made it).
                if let owner = session.ownerAgent, let path = session.worktreePath {
                    store.findRoot(projectID)?.recordWorktreeOwner(worktree: path, owner: owner)
                }
                store.scheduleSave()
            }
            return AnyCodable(sessionDict(session))

        case "adopt_external_session":
            // Registers an EXTERNALLY-HOSTED Claude team member: the caller
            // (an `orc adopt` process, typically inside an IDE terminal tab)
            // owns the PTY; we own the tree entry + channel identity. The
            // caller must report its pid — `orc adopt` execs through the
            // login shell into the claude launch command, so signaling that
            // pid signals Claude (close_terminal / cancel_task fallback).
            guard let root = store.findRoot(projectID) else {
                throw CommandError("project root not found")
            }
            guard let pid = req.args?["pid"]?.int, pid > 0 else {
                throw CommandError("pid required (the adopting process's pid)")
            }
            let extFM = FileManager.default
            let extCwd: String
            if let explicit = req.args?["cwd"]?.string, !explicit.isEmpty {
                let resolved = explicit.hasPrefix("/")
                    ? explicit
                    : URL(fileURLWithPath: explicit, relativeTo: URL(fileURLWithPath: root.cwd)).standardizedFileURL.path
                var isDir: ObjCBool = false
                guard extFM.fileExists(atPath: resolved, isDirectory: &isDir), isDir.boolValue else {
                    throw CommandError("cwd does not exist or is not a directory: \(resolved)")
                }
                extCwd = resolved
            } else {
                extCwd = root.cwd
            }
            // Same upfront agent-file validation as new_agent_terminal —
            // surface a typo here, not as a confused default-identity Claude.
            let extAgent = req.args?["agent"]?.string
            if let extAgent, !extAgent.isEmpty {
                let agentPath = (root.cwd as NSString)
                    .appendingPathComponent(".claude/agents/\(extAgent).md")
                guard extFM.fileExists(atPath: agentPath) else {
                    throw CommandError("agent not found: .claude/agents/\(extAgent).md (project root: \(root.cwd))")
                }
            }
            let extAgentForSpawn: String? = (extAgent?.isEmpty == false) ? extAgent : nil
            let extModel = req.args?["model"]?.string
            let extModelForSpawn: String? = (extModel?.isEmpty == false) ? extModel : nil
            var extName = req.args?["name"]?.string
            // A worker adopted inside a linked worktree (the IDEA plugin's
            // "in Worktree" action: `orc worktree` then `orc adopt` in the
            // printed path) gets the same worktree identity as an in-app
            // worktree spawn — branch subtitle, Merge & Cleanup menu, and
            // the `wt:<slug>` default title.
            let extWorktreeBranch: String? = Worktrees.isLinkedWorktree(extCwd)
                ? Worktrees.currentBranch(repoPath: extCwd)
                : nil
            if let extWorktreeBranch, extName?.isEmpty != false {
                extName = "wt:\(extWorktreeBranch.split(separator: "/").last.map(String.init) ?? extWorktreeBranch)"
            }
            // The in-app spawn path installs hooks from `resume()`; there is
            // no resume for external sessions, so install here — every
            // managed session (external included) gets the SessionStart/Stop
            // hooks + Bash denylist guard.
            ClaudeTerminal.ensureProjectHook(at: extCwd)
            // The project's Claude profile rides in the launch command, so
            // the IDE tab runs on the same account as in-app spawns.
            let extConfigDir = store.claudeConfigDir(forProjectID: root.id)
            let extSession = store.addExternalClaudeChild(
                ofRoot: root,
                initialCwd: extCwd,
                customTitle: extName,
                agent: extAgentForSpawn,
                model: extModelForSpawn,
                pid: Int32(pid)
            )
            extSession.claudeConfigDir = extConfigDir
            if let extWorktreeBranch {
                extSession.worktreePath = extCwd
                extSession.worktreeBranch = extWorktreeBranch
                let forked = req.args?["worktree_forked_from"]?.string
                extSession.worktreeForkedFrom = (forked?.isEmpty == false) ? forked : nil
                root.assignMissingWorktreeColors()
            }
            // The caller boots Claude itself — hand it the exact command the
            // in-app spawn would have typed into the PTY (agent/model flags,
            // prompt-extension append, quoting — all identical).
            let launch = ClaudeTerminal.launchCommand(
                resumeID: nil,
                projectDir: extCwd,
                agent: extAgentForSpawn,
                model: extModelForSpawn,
                configDir: extConfigDir,
                docsFolder: AgentDocsFolders.launchFolder(projectID: projectID, session: extSession.id)
            )
            var extDict = sessionDict(extSession)
            extDict["launch_command"] = launch
            return AnyCodable(extDict)

        case "agent_state":
            // `orc agent-state` — one agent (Claude/Grok) hook firing. Quiet on
            // unknown sessions: hooks fire in every project that carries our
            // settings, including terminals this connection can't see.
            guard let sessionID = argUUID(req, "session_id"),
                  findInProject(sessionID, projectID: projectID) != nil,
                  let event = req.args?["event"]?.string, !event.isEmpty else {
                return nil
            }
            let stateEvent = AgentStateEvent(
                hookEvent: event,
                notificationType: req.args?["notification_type"]?.string,
                toolName: req.args?["tool_name"]?.string,
                message: req.args?["message"]?.string,
                lastAssistantMessage: req.args?["last_assistant_message"]?.string,
                backgroundTasks: req.args?["background_tasks"]?.string
                    .flatMap { try? JSONDecoder().decode([BackgroundTask].self, from: Data($0.utf8)) } ?? [],
                filePath: req.args?["file_path"]?.string,
                pattern: req.args?["pattern"]?.string,
                command: req.args?["command"]?.string,
                cwd: req.args?["cwd"]?.string
            )
            store.applyAgentState(terminalID: sessionID, event: stateEvent)
            if event == "PostToolUse" { toolUseObserver?(projectID, sessionID, stateEvent) }
            return nil

        case "set_agent_session":
            // `orc session` — an agent's SessionStart hook (Claude or Grok).
            guard let terminalStr = req.args?["terminal_id"]?.string,
                  let terminalID = UUID(uuidString: terminalStr) else {
                throw CommandError("terminal_id required")
            }
            guard let claudeSessionID = req.args?["agent_session_id"]?.string,
                  !claudeSessionID.isEmpty else {
                throw CommandError("agent_session_id required")
            }
            guard findInProject(terminalID, projectID: projectID) != nil else {
                throw CommandError("terminal not found in current project")
            }
            store.setClaudeSessionID(terminalID: terminalID, claudeSessionID: claudeSessionID)
            agentSessionObserver?(projectID, terminalID, req.args?["source"]?.string)
            // `source` is the SessionStart payload's field (startup / resume /
            // clear / compact); only `compact` means anything more here.
            if req.args?["source"]?.string == "compact" {
                notifyCompacted(terminalID: terminalID, projectID: projectID)
                // Compaction fires no Stop: it is the turn end the queue waits for.
                if let session = findInProject(terminalID, projectID: projectID) {
                    store.promptQueue.compacted(session)
                }
            }
            return nil

        case "compact_terminal":
            return try compactTerminal(req: req, projectID: projectID)

        case "queue_prompt":
            return try queuePrompt(req: req, projectID: projectID)

        case "tracked_issues":
            return try trackedIssues(req: req, projectID: projectID)
        case "tracked_issue_add":
            return try trackedIssueAdd(req: req, projectID: projectID)
        case "tracked_issue_update":
            return try trackedIssueUpdate(req: req, projectID: projectID)
        case "tracked_issue_remove":
            return try trackedIssueRemove(req: req, projectID: projectID)

        case "set_homework_check":
            return try setHomeworkCheck(req: req, projectID: projectID)

        case "close_terminal":
            guard let id = argUUID(req, "id") else { throw CommandError("id required") }
            guard let session = findInProject(id, projectID: projectID) else {
                throw CommandError("session not found in current project")
            }
            store.remove(session)
            return nil

        case "rename_terminal":
            guard let id = argUUID(req, "id") else { throw CommandError("id required") }
            guard let session = findInProject(id, projectID: projectID) else {
                throw CommandError("session not found in current project")
            }
            let name = (req.args?["name"])?.string ?? ""
            // Empty string → clear customTitle. Non-empty → auto-bump on
            // collision so two terminals in the same project can never share
            // a displayTitle (breaks name-based address resolution).
            let deduped = store.uniqueDisplayTitle(proposed: name.isEmpty ? nil : name, inProjectID: projectID, excludingSessionID: id)
            session.setCustomTitle(deduped ?? "")
            store.scheduleSave()
            return nil

        case "select_terminal":
            guard let id = argUUID(req, "id") else { throw CommandError("id required") }
            guard findInProject(id, projectID: projectID) != nil else {
                throw CommandError("session not found in current project")
            }
            store.selectedID = id
            return nil

        case "list_agents":
            return AnyCodable(["agents": allAgents(projectID: projectID)])

        case "create_worktree":
            return try await createWorktree(req: req, connection: connection)

        case "remove_worktree":
            return try await removeWorktree(req: req, connection: connection)

        case "project_settings":
            return try projectSettings(req: req, connection: connection)

        case "subscribe":
            guard let id = argUUID(req, "session_id") else {
                throw CommandError("session_id required")
            }
            guard let session = findInProject(id, projectID: projectID) else {
                throw CommandError("session not in current project")
            }
            // A subscribing session is, by definition, a Claude terminal —
            // whether it was spawned via `new_agent_terminal` or the user
            // launched `claude` inside a plain shell. Flip the flag so the
            // sidebar's Team section picks it up and it leaves the plain-
            // Terminals list. Sticky: we never flip back to false.
            if !session.isClaudeTerminal {
                session.kind = .claude
                store.scheduleSave()
            }
            let key = ObjectIdentifier(connection)
            var projectSubs = subscriptions[projectID] ?? [:]
            var sessionSubs = projectSubs[id] ?? []
            sessionSubs.insert(key)
            projectSubs[id] = sessionSubs
            subscriptions[projectID] = projectSubs
            subscriberSeq += 1
            subscribers[key] = ChannelSubscriber(
                seq: subscriberSeq,
                channels: req.args?["channels"]?.bool ?? true
            )
            refreshPresence()
            // Flush buffered messages for this session to the new subscriber.
            let recent = broker.recent(projectID: projectID, sessionID: id, limit: 50)
            for msg in recent {
                pushEvent(to: connection, message: msg)
            }
            return AnyCodable(["flushed": recent.count])

        case "mark_read":
            guard let id = argUUID(req, "session_id") else {
                throw CommandError("session_id required")
            }
            guard findInProject(id, projectID: projectID) != nil else {
                throw CommandError("session not in current project")
            }
            broker.markRead(projectID: projectID, sessionID: id)
            return nil

        case "send_message":
            return try sendMessage(req: req, connection: connection)

        case "get_messages":
            guard let sessionID = argUUID(req, "session_id") else {
                throw CommandError("session_id required")
            }
            guard findInProject(sessionID, projectID: projectID) != nil else {
                throw CommandError("session not in current project")
            }
            let limit = (req.args?["limit"]?.int) ?? 20
            let recent = broker.recent(projectID: projectID, sessionID: sessionID, limit: limit)
            return AnyCodable(["messages": recent.map(\.dictRepresentation)])

        case "list_agents_md":
            let path = try resolveProjectRoot(req, connection: connection)
            let items = subagentStore.list(inProject: path)
            return AnyCodable([
                "project_path": path,
                "agents": items.map { summary -> [String: Any] in
                    var entry: [String: Any] = [
                        "name": summary.frontmatterName ?? summary.ref.name,
                        "filename": summary.ref.filename,
                        "path": summary.ref.url.path,
                    ]
                    if let err = summary.parseError { entry["parse_error"] = err }
                    return entry
                },
            ])

        case "read_agent_md":
            let path = try resolveProjectRoot(req, connection: connection)
            guard let name = req.args?["name"]?.string, !name.isEmpty else {
                throw CommandError("name required")
            }
            do {
                let (ref, content) = try subagentStore.readByName(projectRoot: path, name: SubagentStore.sanitizeName(name))
                return AnyCodable([
                    "name": ref.name,
                    "content": content,
                    "project_path": path,
                    "path": ref.url.path,
                ])
            } catch {
                throw CommandError("subagent '\(name)' not found at \(path)/.claude/agents")
            }

        case "create_agent_md":
            let path = try resolveProjectRoot(req, connection: connection)
            guard let name = req.args?["name"]?.string, !name.isEmpty else {
                throw CommandError("name required")
            }
            guard let content = req.args?["content"]?.string, !content.isEmpty else {
                throw CommandError("content required (must include YAML frontmatter)")
            }
            let ref = try subagentStore.create(projectRoot: path, name: name, content: content)
            return AnyCodable([
                "name": ref.name,
                "filename": ref.filename,
                "path": ref.url.path,
                "project_path": path,
                "note": Self.subagentReloadNote,
            ])

        case "update_agent_md":
            let path = try resolveProjectRoot(req, connection: connection)
            guard let name = req.args?["name"]?.string, !name.isEmpty else {
                throw CommandError("name required")
            }
            guard let content = req.args?["content"]?.string else {
                throw CommandError("content required")
            }
            let ref = try subagentStore.update(projectRoot: path, name: name, content: content)
            return AnyCodable([
                "name": ref.name,
                "project_path": path,
                "path": ref.url.path,
                "note": Self.subagentReloadNote,
            ])

        case "delete_agent_md":
            let path = try resolveProjectRoot(req, connection: connection)
            guard let name = req.args?["name"]?.string, !name.isEmpty else {
                throw CommandError("name required")
            }
            try subagentStore.deleteByName(projectRoot: path, name: name)
            return AnyCodable([
                "deleted": true,
                "note": Self.subagentReloadNote,
            ])

        case "send_agent_message":
            return try sendAgentMessage(req: req, connection: connection)

        case "get_narration_mode":
            // Fail-closed, quiet: unknown or cross-project sessions report
            // `off` so `orc agent-stop` silently skips narration for any
            // terminal that isn't reachable from this connection's project.
            // Piggybacks the summariser config so `orc agent-stop` can
            // make the raw-vs-summary decision without a second round-trip.
            guard let sessionID = argUUID(req, "session_id"),
                  let session = findInProject(sessionID, projectID: projectID) else {
                return AnyCodable([
                    "mode": NarrationMode.off.rawValue,
                    "summarise_enabled": store.summariseEnabled,
                    "summary_threshold": store.summaryThreshold,
                ])
            }
            return AnyCodable([
                "mode": session.narrationMode.rawValue,
                "summarise_enabled": store.summariseEnabled,
                "summary_threshold": store.summaryThreshold,
            ])

        case "narrate":
            // Fail-closed, quiet: if the session can't be found in this
            // connection's project, or narration is off, respond ok without
            // speaking. `orc agent-stop` can invoke this without knowing
            // the current mode (the mode check upstream is an optimisation,
            // not a correctness gate).
            guard let sessionID = argUUID(req, "session_id") else {
                throw CommandError("session_id required")
            }
            guard let session = findInProject(sessionID, projectID: projectID),
                  session.narrationMode != .off else {
                Log.info("narrate: session \(sessionID) missing from project or mode=off — dropping")
                return nil
            }
            guard let text = req.args?["text"]?.string else {
                throw CommandError("text required")
            }
            Log.info("narrate: session=\(sessionID.uuidString.prefix(8)) mode=\(session.narrationMode.rawValue) chars=\(text.count) text=\(Narrator.logPreview(text))")
            store.recordNarration(terminalID: sessionID, text: text)
            Narrator.speak(text)
            return nil

        // `list_commands` / `read_command` / `create_command` /
        // `update_command` / `delete_command` were removed alongside the
        // sidebar Slash Commands section. The on-disk surface is now
        // `<projectRoot>/.claude/skills/<name>/SKILL.md` (Claude Code
        // unified commands and skills); browse it via the file-tree
        // sidebar. The MCP tools and any agent workflow that needs to
        // edit a skill should use direct filesystem reads/writes.

        case "list_localhost_subdomains":
            let (proxy, mappings) = LocalhostSubdomains.listMappings()
            return AnyCodable([
                "proxy": proxy,
                "mappings": mappings.map { m -> [String: Any] in
                    ["subdomain": m.subdomain, "target": m.target, "url": m.url]
                },
                "domains": LocalhostSubdomains.listDomains(),
            ])

        case "create_localhost_subdomain":
            return try createLocalhostSubdomain(req: req, connection: connection)

        // MARK: - Reminders (assistant tools; globally exposed)
        //
        // `ReminderStore` — reminders with recurrence + pre-alerts that
        // ring as real alarms on the iPhone (AlarmKit via the phone link).
        // Deliberately NOT scoped to a project: single-user machine.

        case "create_reminder":
            do {
                let fields = try Self.reminderFields(req.args ?? [:])
                guard fields.due != nil else {
                    throw CommandError("due required (yyyy-MM-dd → 09:00, or an ISO8601 date-time like 2026-09-03T10:00)")
                }
                let out = try await ReminderStore.shared.create(fields)
                return AnyCodable(["reminder": Self.reminderDict(out.reminder), "message": out.message])
            } catch let e as ReminderError { throw CommandError(e.message) }

        case "update_reminder":
            guard let id = req.args?["id"]?.string, !id.isEmpty else { throw CommandError("id required") }
            do {
                let out = try await ReminderStore.shared.update(id: id, try Self.reminderFields(req.args ?? [:]))
                return AnyCodable(["reminder": Self.reminderDict(out.reminder), "message": out.message])
            } catch let e as ReminderError { throw CommandError(e.message) }

        case "get_reminder":
            guard let id = req.args?["id"]?.string, !id.isEmpty else { throw CommandError("id required") }
            guard let r = ReminderStore.shared.reminder(id) else { throw CommandError("No reminder with id \(id).") }
            return AnyCodable(["reminder": Self.reminderDict(r)])

        case "list_reminders":
            var items = ReminderStore.shared.list(includeCompleted: req.args?["include_completed"]?.bool ?? false)
            if let days = req.args?["due_within_days"]?.int {
                let cutoff = Date().addingTimeInterval(TimeInterval(days) * 86400)
                items = items.filter { r in
                    guard let n = ReminderSchedule.nextOccurrence(of: r, from: Date()) else { return r.completed }
                    return n <= cutoff
                }
            }
            if let q = req.args?["search"]?.string?.lowercased(), !q.isEmpty {
                items = items.filter { $0.title.lowercased().contains(q) || ($0.note?.lowercased().contains(q) ?? false) }
            }
            return AnyCodable(["reminders": items.map(Self.reminderDict), "count": items.count])

        case "complete_reminder":
            guard let id = req.args?["id"]?.string, !id.isEmpty else { throw CommandError("id required") }
            do {
                let out = try await ReminderStore.shared.complete(id: id)
                return AnyCodable(["reminder": Self.reminderDict(out.reminder), "message": out.message])
            } catch let e as ReminderError { throw CommandError(e.message) }

        case "delete_reminder":
            guard let id = req.args?["id"]?.string, !id.isEmpty else { throw CommandError("id required") }
            do {
                let out = try await ReminderStore.shared.delete(id: id)
                return AnyCodable(["deleted": true, "id": id, "message": out.message])
            } catch let e as ReminderError { throw CommandError(e.message) }

        case "speak":
            // Agent-initiated TTS through the in-app Narrator pipeline
            // (serial queue, peak-normalise, optional ducking, stop()).
            // Unlike `narrate`, this is NOT gated on a session's narration
            // mode — the calling agent decided to speak; that's the gate.
            guard let text = req.args?["text"]?.string,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CommandError("text required")
            }
            Log.info("speak: chars=\(text.count) text=\(Narrator.logPreview(text))")
            Narrator.speak(text)
            return AnyCodable(["speaking": true])

        case "watch_video", "video_frames", "video_transcript":
            // Keyframes + transcript through crv (VideoWatch/). Runs on the
            // VideoWatcher actor, so a minutes-long analysis never holds the
            // main actor.
            return try await VideoWatchCommands.execute(req.cmd, args: req.args)

        case "ask_grok":
            // Web + X research by Grok (`grok -p`, AskGrok/). A run takes
            // seconds to minutes; it never holds the main actor.
            return try await AskGrok.execute(req.args)

        case "grok_image":
            // Image generation / editing by xAI Imagine through `grok -p`
            // (GrokImage/). ~30 s per image; never holds the main actor.
            return try await GrokImage.execute(req.args)

        case "grok_video":
            // Video generation by xAI Imagine through `grok -p`
            // (GrokVideo/). Minutes per video; never holds the main actor.
            return try await GrokVideo.execute(req.args)

        case "password_search":
            guard let handlers = passwordHandlers else {
                throw CommandError("password_search not available — V1 must install passwordHandlers on ControlServer")
            }
            return try await handlers.search(req)

        case "password_fill":
            guard let handlers = passwordHandlers else {
                throw CommandError("password_fill not available — V1 must install passwordHandlers on ControlServer")
            }
            return try await handlers.fill(req)

        case "password_save":
            guard let handlers = passwordHandlers else {
                throw CommandError("password_save not available — V1 must install passwordHandlers on ControlServer")
            }
            return try await handlers.save(req)

        case "pr_context", "pr_list_findings", "pr_add_finding", "pr_update_finding", "pr_delete_finding", "pr_review_instructions":
            guard let handlers = pullRequestHandlers else {
                throw CommandError("\(req.cmd) not available — pullRequestHandlers not installed on ControlServer")
            }
            let ctx = CommandContext(projectID: connection.projectID, sessionID: argUUID(req, "session_id"))
            switch req.cmd {
            case "pr_context": return try await handlers.context(req, ctx)
            case "pr_list_findings": return try await handlers.listFindings(req, ctx)
            case "pr_add_finding": return try await handlers.addFinding(req, ctx)
            case "pr_update_finding": return try await handlers.updateFinding(req, ctx)
            case "pr_review_instructions": return try await handlers.instructions(req, ctx)
            default: return try await handlers.deleteFinding(req, ctx)
            }
        case _ where SecurityCommandHandlers.commands.contains(req.cmd):
            guard let handlers = securityHandlers else {
                throw CommandError("\(req.cmd) not available — securityHandlers not installed on ControlServer")
            }
            let ctx = CommandContext(projectID: connection.projectID, sessionID: argUUID(req, "session_id"))
            switch req.cmd {
            case "cve_project_findings": return try await handlers.projectFindings(req, ctx)
            case "cve_get": return try await handlers.get(req, ctx)
            case "cve_search": return try await handlers.search(req, ctx)
            case "cve_check_package": return try await handlers.checkPackage(req, ctx)
            case "cve_check_changes": return try await handlers.checkChanges(req, ctx)
            case "cve_field_report": return try await handlers.fieldReport(req, ctx)
            case "cve_mitigate": return try await handlers.mitigate(req, ctx)
            case "cve_fix_opened": return try await handlers.fixOpened(req, ctx)
            case "cve_outdated":
                guard let outdated = handlers.outdated else { throw CommandError("cve_outdated not available in this build") }
                return try await outdated(req, ctx)
            default: return try await handlers.ignore(req, ctx)
            }
        case _ where req.cmd.hasPrefix("db_"):
            guard let handlers = databaseHandlers, handlers.commands.contains(req.cmd) else {
                throw CommandError("\(req.cmd) not available — databaseHandlers not installed on ControlServer")
            }
            let ctx = CommandContext(projectID: connection.projectID, sessionID: argUUID(req, "session_id"))
            return try await handlers.handle(req, ctx)
        case _ where req.cmd.hasPrefix("docs_") || req.cmd.hasPrefix("artifact_"):
            guard let handlers = projectDocsHandlers, handlers.commands.contains(req.cmd) else {
                throw CommandError("\(req.cmd) not available — projectDocsHandlers not installed on ControlServer")
            }
            let ctx = CommandContext(projectID: connection.projectID, sessionID: argUUID(req, "session_id"))
            return try await handlers.handle(req, ctx)
        case "youtube_download", "youtube_download_status", "youtube_library":
            guard let handler = youTubeDownloadHandler else {
                throw CommandError("\(req.cmd) not available — youTubeDownloadHandler not installed on ControlServer")
            }
            return try await handler(req)
        case "video_stock_keys":
            // The stock media keys, for `tools/stock`: only the Video tab's
            // agents read them. On the video workspace's own socket, or a
            // video's agent among its project's terminals, named by the
            // session id `lib.app` sends.
            let onVideoSocket = store.videoRoot.map { connection.projectID == $0.id } ?? false
            let caller = req.args?["session_id"]?.string.flatMap(UUID.init(uuidString:)).flatMap { store.findSession($0) }
            let isVideoAgent = caller.map { $0.projectID == connection.projectID && store.video(ofAgent: $0) != nil } ?? false
            guard onVideoSocket || isVideoAgent else {
                throw CommandError("video_stock_keys answers only the Video tab's agents")
            }
            let values = await Task.detached { StockMediaKeys.values() }.value
            return AnyCodable(values)
        case "doctor":
            guard let handler = doctorHandler else {
                throw CommandError("doctor not available — doctorHandler not installed on ControlServer")
            }
            return try await handler(req)
        case _ where XDraftCommands.commands.contains(req.cmd):
            return try await xDraftCommand(req, connection: connection)

        case "list_runs":
            return try listRuns(req: req, connection: connection)
        case "read_run":
            return try readRun(req: req, connection: connection)
        case "create_run":
            return try createRun(req: req, connection: connection)
        case "update_run":
            return try updateRun(req: req, connection: connection)
        case "delete_run":
            return try deleteRun(req: req, connection: connection)
        case "start_run":
            return try startRun(req: req, connection: connection)
        case "stop_run":
            return try stopRun(req: req, connection: connection)
        case "tail_run_output":
            return try tailRunOutput(req: req, connection: connection)
        case "search_run_output":
            return try searchRunOutput(req: req, connection: connection)

        default:
            throw CommandError("unknown cmd: \(req.cmd)")
        }
    }

    /// Provision a fresh git worktree forked off the calling project's
    /// **Project default branch** (`RootProject.defaultBranch`), seed it
    /// with `.claude/` via `ProjectInitializer`, and detect
    /// the Node package manager — all in one server-side transaction. This
    /// is the `create_worktree` MCP tool's backing command, used by the
    /// Foreman to spawn each PM into an isolated worktree (PRD_25).
    ///
    /// The base is first brought up to date with its remote
    /// (`Worktrees.syncBranchFromRemote`, off main); `base_sync` (a code,
    /// `BranchSync.code`), `base_sync_message` and `base_up_to_date`
    /// report how that went. A local branch with no upstream (a manager's
    /// own branch) is `no_upstream` and up to date.
    ///
    /// Returns `ok: true` always. The `result` dict is either the
    /// success shape (`worktree_path`, `branch`, `base`, `base_sync`,
    /// `base_up_to_date`, `node_install_prefix`) or a discriminated failure
    /// (`{ error: <class>, message: <detail> }`). A discriminated `result`
    /// — rather than `ok: false` — lets the Foreman branch on a stable
    /// field instead of pattern-matching `error` text. The three failure
    /// classes are `default_branch_unset`, `default_branch_stale`, and
    /// `worktree_create_failed`.
    ///
    /// Load-bearing invariant: the `projectSocketPath` handed to
    /// `ProjectInitializer.initialize` is the PARENT project's socket path
    /// (`root.controlSocketPath`), NOT a new per-worktree one — that's what
    /// keeps the spawned PM's `orc mcp` subprocess connected to the same
    /// listener the Foreman is on (see CONTEXT.md "Project-keyed
    /// transport"). Mirrors `TerminalStore.createWorktreeForDispatch`.
    @MainActor
    private func createWorktree(req: Request, connection: ClientConnection) async throws -> AnyCodable? {
        guard let root = store.findRoot(connection.projectID) else {
            throw CommandError("project not open: \(connection.projectID)")
        }
        let hint = req.args?["hint"]?.string
        let repo = root.cwd
        let explicit = req.args?["base"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let fromCurrent = req.args?["base_from_current_branch"]?.bool == true
        let configured = root.defaultBranch?.trimmingCharacters(in: .whitespacesAndNewlines)

        // Every git step — base resolution, the remote sync (network) and
        // `worktree add` — runs off the main actor so the UI never stalls
        // on a fetch.
        enum Outcome { case failure(code: String, message: String), created(Worktrees.Created, BranchSync) }
        let outcome = await Task.detached { () -> Outcome in
            // Resolve the base branch. An explicit `base` arg overrides; when
            // absent we fall back to the project's configured default branch.
            // `default_branch_unset` / `default_branch_stale` only apply to the
            // fallback path — an explicit `base` is the caller's responsibility
            // and surfaces a `worktree_create_failed` if it doesn't resolve.
            let base: String
            if let explicit {
                base = explicit
            } else if fromCurrent, let current = Worktrees.currentBranch(repoPath: repo) {
                // `orc worktree` (the IDEA plugin) forks from what the user has
                // checked out; detached HEAD falls through to the default branch.
                base = current
            } else {
                guard let configured, !configured.isEmpty else {
                    return .failure(code: "default_branch_unset",
                                    message: "Project default branch is unset — set one in Project Settings before creating a worktree.")
                }
                // Stale = configured but no longer a local branch.
                guard Worktrees.localBranches(repoPath: repo).contains(configured) else {
                    return .failure(code: "default_branch_stale",
                                    message: "Project default branch '\(configured)' is no longer present locally. Pick a new one in Project Settings.")
                }
                base = configured
            }
            // Bring the base up to date with its remote before forking. A
            // base that can't be (diverged, blocked, offline) still forks,
            // from the local branch: the caller gets the reason in
            // `base_sync`.
            let sync = Worktrees.syncBranchFromRemote(repoPath: repo, branch: base)
            do {
                return .created(try Worktrees.create(repoPath: repo, hint: hint, base: base), sync)
            } catch {
                let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                return .failure(code: "worktree_create_failed", message: detail)
            }
        }.value

        guard case .created(let created, let sync) = outcome else {
            if case .failure(let code, let message) = outcome { return Self.worktreeError(code, message) }
            return nil
        }
        if !sync.isCurrent { Log.info("create_worktree: \(sync.message(branch: created.base))") }
        // Seed it against the PARENT project's socket, detect the node PM.
        ProjectInitializer.initialize(projectRoot: created.path)
        ProjectInitializer.mirrorLocalClaudeFiles(from: repo, into: created.path)
        let nodePrefix = Worktrees.detectNodePackageManager(repoPath: created.path)?.installCommand
        // The fork added a local branch — same refresh addWorktreeClaudeChild does.
        root.refreshLocalBranches()
        // The calling agent made it: the worktree picker nests it there.
        if let caller = argUUID(req, "session_id").flatMap({ findInProject($0, projectID: connection.projectID) }),
           root.recordWorktreeOwner(worktree: created.path, owner: caller) {
            store.scheduleSave()
        }

        var result: [String: Any] = [
            "worktree_path": created.path,
            "branch": created.branch,
            "base": created.base,
            "base_sync": sync.code,
            "base_sync_message": sync.message(branch: created.base),
            "base_up_to_date": sync.isCurrent,
        ]
        // Emit the key explicitly as NSNull when there's no node PM so the
        // result shape is stable (keys always present).
        result["node_install_prefix"] = nodePrefix ?? NSNull()
        return AnyCodable(result)
    }

    /// Build the discriminated-failure `result` payload for `create_worktree`
    /// and `remove_worktree`.
    static func worktreeError(_ code: String, _ message: String) -> AnyCodable {
        AnyCodable(["error": code, "message": message])
    }

    /// Spawn a top-level plain shell under the connection's project root,
    /// wait one runloop turn for the PTY to come up, then feed it the
    /// `setup-local-https.sh ...` invocation so the user can answer the
    /// inevitable `sudo` prompts in that terminal. Returns the spawned
    /// terminal id + the resulting URL — the caller can `select_terminal`
    /// it to bring it forward.
    @MainActor
    private func createLocalhostSubdomain(req: Request, connection: ClientConnection) throws -> AnyCodable? {
        guard let subdomainRaw = req.args?["subdomain"]?.string, !subdomainRaw.isEmpty else {
            throw CommandError("subdomain required (e.g. 'backend')")
        }
        guard let targetRaw = req.args?["target"]?.string, !targetRaw.isEmpty else {
            throw CommandError("target required (e.g. 'localhost:8080' or '8080')")
        }
        guard let label = LocalhostSubdomains.normalizeSubdomain(subdomainRaw) else {
            throw CommandError("invalid subdomain: must match [A-Za-z0-9_-]+ (no dots besides the .localhost suffix)")
        }
        guard let target = LocalhostSubdomains.normalizeTarget(targetRaw) else {
            throw CommandError("invalid target: must be a port (e.g. 8080) or 'localhost:<port>'")
        }
        guard let scriptPath = LocalhostSubdomains.scriptPath() else {
            throw CommandError("setup-local-https.sh not found — bundle missing the localhost-subdomains resource")
        }
        guard let root = store.findRoot(connection.projectID) else {
            throw CommandError("project not open")
        }

        let session = store.addChild(ofRoot: root, autoSelect: false)
        session.setCustomTitle("localhost-subdomain: \(label)")
        store.scheduleSave()

        let url = "https://\(label).localhost"
        // Quote args ourselves; the PTY sees the literal command line we
        // feed it. Single-quote-escape everything so spaces / odd chars in
        // the script path can't break the line.
        let q = { (s: String) -> String in
            "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let line = "\(q(scriptPath)) \(q(url)) \(q(target))"

        // The PTY isn't ready immediately — `addChild(ofRoot:)` calls
        // `wireAndResume` synchronously but the LocalProcessTerminalView
        // forks the shell asynchronously. 250ms matches the Claude-startup
        // delay used elsewhere; gives the prompt time to print before we
        // type into it.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak session] in
            session?.view?.send(txt: line + "\n")
        }

        return AnyCodable([
            "terminal_id": session.id.uuidString,
            "url": url,
            "subdomain": "\(label).localhost",
            "target": target,
            "note": "Spawned a terminal running setup-local-https.sh. The user must answer the sudo prompt(s) for first-time setup (port 443, LaunchDaemon install). Use select_terminal with terminal_id to bring it forward.",
        ])
    }

    // MARK: - Project-root resolution

    /// Project root for PRD / subagent / template commands. The caller's
    /// project context comes from the listening socket, not the payload.
    /// If the caller passes an explicit `project_path`, it MUST equal the
    /// connection's project root — otherwise we reject with a clear error.
    @MainActor
    private func resolveProjectRoot(_ req: Request, connection: ClientConnection) throws -> String {
        guard let root = store.findRoot(connection.projectID) else {
            throw CommandError("project not open: \(connection.projectID)")
        }
        let contextRoot = root.cwd
        if let explicit = req.args?["project_path"]?.string, !explicit.isEmpty {
            if standardize(explicit) != standardize(contextRoot) {
                throw CommandError("project_path outside current project")
            }
        }
        return contextRoot
    }

    /// The checkout a run command targets: an explicit `checkout` (a linked
    /// worktree root, or the project root for the main checkout), else the
    /// calling agent's worktree, else the main checkout (nil).
    @MainActor
    private func runCheckout(_ req: Request, projectRoot: String) -> String? {
        if let explicit = req.args?["checkout"]?.string, !explicit.isEmpty {
            let path = WorktreeTeamGrouping.normalize(explicit)
            return path == WorktreeTeamGrouping.normalize(projectRoot) ? nil : path
        }
        guard let id = req.args?["session_id"]?.string.flatMap(UUID.init(uuidString:)),
              let wt = store.findSession(id)?.worktreePath, !wt.isEmpty else { return nil }
        return WorktreeTeamGrouping.normalize(wt)
    }

    /// Normalize a path for equality comparison — strips trailing slashes
    /// and collapses `.` / `..` — so `/a/b/` and `/a/b` match, and so does
    /// `/a/b/../b`.
    private func standardize(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    @MainActor
    private func requireSameProject(_ id: UUID, projectID: UUID, context: String) throws {
        if id != projectID {
            throw CommandError("\(context) not in current project")
        }
    }

    @MainActor
    private func sendAgentMessage(req: Request, connection: ClientConnection) throws -> AnyCodable? {
        let projectID = connection.projectID
        guard let to = req.args?["to"]?.string, !to.isEmpty else { throw CommandError("to required") }
        guard let agentName = req.args?["agent"]?.string, !agentName.isEmpty else {
            throw CommandError("agent required")
        }
        let replyTo = req.args?["reply_to"]?.string
        let fromSessionID = argUUID(req, "from") ?? argUUID(req, "from_session_id")

        // Sender must be in the connection's project if provided.
        if let sid = fromSessionID, findInProject(sid, projectID: projectID) == nil {
            throw CommandError("sender not in current project")
        }

        let senderSession = fromSessionID.flatMap { findInProject($0, projectID: projectID) }
        let senderTitle = senderSession?.displayTitle ?? "unknown"
        let projectRoot = try resolveProjectRoot(req, connection: connection)

        // Load the subagent body (frontmatter stripped).
        let body: String
        do {
            let (_, parsedBody, _) = try subagentStore.readBody(
                projectRoot: projectRoot,
                name: SubagentStore.sanitizeName(agentName)
            )
            body = parsedBody
        } catch {
            throw CommandError("subagent '\(agentName)' not found or invalid at \(projectRoot)/.claude/agents: \(error.localizedDescription)")
        }

        // Resolve recipients within the connection's project; a name
        // prefers the caller's own worktree / subtree (`resolveAddressStrict`).
        let resolved = try resolveAddressStrict(to, projectID: projectID, callerSessionID: fromSessionID)
        if resolved.isEmpty {
            throw CommandError("no sessions match \(to)")
        }
        let recipientTitle: String
        if let uuid = UUID(uuidString: to), let s = findInProject(uuid, projectID: projectID) {
            recipientTitle = s.displayTitle
        } else {
            recipientTitle = to
        }

        var values: [String: String] = [:]
        if let sid = fromSessionID {
            values["MANAGER_ADDRESS"] = Self.managerAddress(title: senderTitle, sessionID: sid)
        } else {
            values["MANAGER_ADDRESS"] = senderTitle
        }
        values["ROLE"] = recipientTitle
        // Track the caller-provided placeholders separately from the
        // auto-injected MANAGER_ADDRESS / ROLE. In identity-match mode (see
        // below) the brief is built from these alone — they ARE the per-task
        // payload, the only part the worker doesn't already have as its
        // system prompt.
        var callerPlaceholders: [(key: String, value: String)] = []
        if let provided = req.args?["placeholders"]?.dict {
            for (k, v) in provided {
                let s = (v as? String) ?? "\(v)"
                values[k] = s
                callerPlaceholders.append((key: k, value: s))
            }
        }

        // Auto-default `TASK_KEY` to empty when the caller didn't pass it.
        // The architect body declares `{{TASK_KEY}}` as a first-class field so
        // a stubbing/grill consult can dispatch as a pure keys-only pointer
        // (no procedure re-typed into TASK_DESCRIPTION). But PRD-level modes
        // (`prd-conformity`, `bootstrap`, `rearchitect`) have no task key —
        // without this default the leftover `{{TASK_KEY}}` would fail the
        // unresolved-placeholder guard and reject those sends. An explicit
        // caller value always wins (the `values[k] = s` above ran first); we
        // only fill the gap. Not added to `callerPlaceholders`, so the
        // brief-only path doesn't emit an empty `TASK_KEY:` line.
        if values["TASK_KEY"] == nil {
            values["TASK_KEY"] = ""
        }

        // Render the full body even when we won't send it: the render is the
        // contract guard that rejects a dispatch with a missing required
        // placeholder (e.g. the architect's MODE). The rendered string is
        // used server-side only here — what we actually deliver is decided by
        // the identity-match check below.
        let (rendered, unresolved) = SubagentRenderer.render(body: body, values: values)
        if !unresolved.isEmpty {
            let names = unresolved.joined(separator: ", ")
            throw CommandError("unresolved placeholders: \(names)")
        }

        // Identity-match: when EVERY resolved recipient already booted with
        // this exact agent identity (`claude --agent <name>` — see
        // `ClaudeTerminal.launchCommand`), the subagent body is already that
        // session's system prompt. Re-sending the rendered body over the
        // channel duplicates it verbatim — the wall-of-text the PM appears to
        // "repeat". In that case we deliver the brief alone (the caller's
        // placeholders), not the body. Mixed/plain recipients fall back to
        // the full body, which is always safe (worst case = prior behavior).
        let sanitizedAgent = SubagentStore.sanitizeName(agentName)
        let allRecipientsAreThisAgent = !resolved.isEmpty && resolved.allSatisfy { id in
            findInProject(id, projectID: projectID)?.agent == sanitizedAgent
        }
        let deliveredBody: String
        if allRecipientsAreThisAgent {
            deliveredBody = Self.briefOnlyContent(placeholders: callerPlaceholders, role: recipientTitle)
        } else {
            deliveredBody = rendered
        }

        // Auto-append a hard-coded "FINAL STEP" trailer so the result-reporting
        // contract is the LAST thing the worker reads. The subagent body's
        // protocol section sits at the top of the brief, but with long
        // TASK_DESCRIPTIONs the protocol is far above the worker's most-recent
        // attention by the time it finishes — workers under Claude Code tend
        // to drop side-channel comms when not pinned hard, executing the work
        // and then going idle without the result message. The trailer fixes
        // that by anchoring the contract at the end of every dispatch. Uses
        // the resolved `MANAGER_ADDRESS` value (already in `values`) so the
        // worker sees a real address, not a placeholder.
        let managerForTrailer = values["MANAGER_ADDRESS"] ?? senderTitle
        let trailer = """


        ---
        FINAL STEP: send a `result` message via `send_message` to `\(managerForTrailer)` with `reply_to` set to this task's id. Without this `result`, your work is invisible to the PM — the task is not done.
        """
        let finalContent = deliveredBody + trailer

        let fromLabel: String
        if let sid = fromSessionID {
            fromLabel = Self.managerAddress(title: senderTitle, sessionID: sid)
        } else {
            fromLabel = req.args?["from_label"]?.string ?? "unknown"
        }
        let message = ChannelMessage(
            id: UUID().uuidString,
            from: fromLabel,
            fromSessionID: fromSessionID,
            to: to,
            toSessionIDs: resolved,
            type: "task",
            content: finalContent,
            replyTo: replyTo,
            timestamp: ISO8601DateFormatter().string(from: Date())
        )
        record(message, projectID: projectID)
        NotificationSound.playTaskAssigned()
        let delivery = deliver(message, projectID: projectID)

        return AnyCodable([
            "message_id": message.id,
            "recipients": resolved.map(\.uuidString),
            "agent_used": agentName,
            "project_path": projectRoot,
            "placeholders_injected": Array(values.keys).sorted(),
            "delivered_to_subscribers": delivery.pushed,
            "typed_into_prompt": delivery.typed,
            // "brief-only" when every recipient already booted with this agent
            // identity (body == their system prompt, so we shipped only the
            // task payload); "full-body" otherwise.
            "delivery_mode": allRecipientsAreThisAgent ? "brief-only" : "full-body",
        ])
    }

    /// `"name:short-uuid"` format reused as both `from` label and
    /// `{{MANAGER_ADDRESS}}` — a recipient can feed it straight back into
    /// `send_message`'s `to` field.
    public static func managerAddress(title: String, sessionID: UUID) -> String {
        "\(title):\(sessionID.uuidString.prefix(8))"
    }

    /// The brief delivered to a recipient that already booted with the
    /// dispatched agent identity (`claude --agent <name>`). The subagent body
    /// is already that session's system prompt, so we ship only the per-task
    /// payload — the caller-supplied placeholders — instead of re-sending the
    /// whole body. `ROLE` / `MANAGER_ADDRESS` are dropped from the block:
    /// the worker knows its own role, and the `MANAGER_ADDRESS` is carried by
    /// the FINAL STEP trailer the caller appends. Placeholder VALUES are
    /// emitted verbatim (one-pass, non-recursive — same contract as
    /// `SubagentRenderer.render`); a stray `{{TOKEN}}` inside a value stays
    /// literal, exactly as it would in the full-body path.
    static func briefOnlyContent(
        placeholders: [(key: String, value: String)],
        role: String
    ) -> String {
        // Drop the auto-injected pair; keep the caller's task payload.
        let lines = placeholders
            .filter { $0.key != "ROLE" && $0.key != "MANAGER_ADDRESS" }
            .map { "\($0.key): \($0.value)" }
        let header = "Task brief for \(role) (your role is already loaded as your system prompt):"
        if lines.isEmpty {
            // No caller payload at all — degenerate but valid. The trailer
            // still tells the worker how to report back.
            return header
        }
        return header + "\n\n" + lines.joined(separator: "\n\n")
    }

    @MainActor
    private func sendMessage(req: Request, connection: ClientConnection) throws -> AnyCodable? {
        let projectID = connection.projectID
        guard let to = req.args?["to"]?.string, !to.isEmpty else { throw CommandError("to required") }
        guard let type = req.args?["type"]?.string, !type.isEmpty else { throw CommandError("type required") }
        guard let content = req.args?["content"]?.string else { throw CommandError("content required") }
        let replyTo = req.args?["reply_to"]?.string
        let fromSessionID = argUUID(req, "from") ?? argUUID(req, "from_session_id")

        // Sender (if given) must be in this project.
        if let sid = fromSessionID, findInProject(sid, projectID: projectID) == nil {
            throw CommandError("sender not in current project")
        }

        let fromLabel: String
        if let fromSessionID, let session = findInProject(fromSessionID, projectID: projectID) {
            fromLabel = Self.managerAddress(title: session.displayTitle, sessionID: fromSessionID)
        } else {
            fromLabel = req.args?["from_label"]?.string ?? "unknown"
        }

        let resolved = try resolveAddressStrict(to, projectID: projectID, callerSessionID: fromSessionID)
        if resolved.isEmpty {
            throw CommandError("no sessions match \(to)")
        }

        let message = ChannelMessage(
            id: UUID().uuidString,
            from: fromLabel,
            fromSessionID: fromSessionID,
            to: to,
            toSessionIDs: resolved,
            type: type,
            content: content,
            replyTo: replyTo,
            timestamp: ISO8601DateFormatter().string(from: Date())
        )
        record(message, projectID: projectID)
        if type == "result" {
            NotificationSound.playJobDone()
        }
        let delivery = deliver(message, projectID: projectID)

        return AnyCodable([
            "id": message.id,
            "matched_sessions": resolved.map(\.uuidString),
            "delivered_to_subscribers": delivery.pushed,
            "typed_into_prompt": delivery.typed,
        ])
    }

    /// Every channel message enters here: the Broker keeps it (and its
    /// subscribers get it pushed by the caller); a Grok recipient also gets
    /// it queued for typing into its prompt — Grok has no push channel.
    @MainActor
    private func record(_ message: ChannelMessage, projectID: UUID) {
        broker.record(projectID: projectID, message: message)
        for id in message.toSessionIDs {
            guard let session = findInProject(id, projectID: projectID), session.engine == .grok,
                  session.isClaudeTerminal, !session.isExternal else { continue }
            store.typedInbox.enqueue(message, to: session)
        }
    }

    @MainActor
    func pushEvent(to connection: ClientConnection, message: ChannelMessage) {
        let event = Event(event: "channel_message", data: AnyCodable(message.dictRepresentation))
        connection.writeEvent(event)
    }

    // MARK: - App-side channel participants

    @MainActor
    public func registerVirtualInbox(projectID: UUID, label: String, inbox: UUID) {
        var perProject = virtualInboxes[projectID] ?? [:]
        perProject[label.lowercased()] = inbox
        virtualInboxes[projectID] = perProject
    }

    /// `label`, `label:<8hex-of-inbox>` or the inbox UUID itself.
    @MainActor
    private func virtualInbox(matching address: String, projectID: UUID) -> UUID? {
        guard let perProject = virtualInboxes[projectID], !perProject.isEmpty else { return nil }
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        for (label, inbox) in perProject {
            if trimmed.lowercased() == label { return inbox }
            if trimmed.uppercased() == inbox.uuidString { return inbox }
            if trimmed.lowercased() == Self.managerAddress(title: label, sessionID: inbox).lowercased() { return inbox }
        }
        return nil
    }

    /// Record + push a message authored by the app itself (no sender
    /// session) into one terminal's channel. Same wire shape a
    /// `send_message` from a manager terminal produces, so the recipient
    /// can reply to `fromLabel` and reach the virtual inbox.
    @MainActor
    @discardableResult
    public func deliverFromApp(projectID: UUID, to sessionID: UUID, fromLabel: String, type: String, content: String) -> ChannelMessage? {
        guard findInProject(sessionID, projectID: projectID) != nil else { return nil }
        let message = ChannelMessage(
            id: UUID().uuidString,
            from: fromLabel,
            fromSessionID: nil,
            to: sessionID.uuidString,
            toSessionIDs: [sessionID],
            type: type,
            content: content,
            replyTo: nil,
            timestamp: ISO8601DateFormatter().string(from: Date())
        )
        record(message, projectID: projectID)
        deliver(message, projectID: projectID)
        return message
    }

    // MARK: - Remote compaction

    /// `compact_terminal {id?, from?, instructions?}` — type `/compact` into a
    /// Claude terminal's prompt (see `ClaudeCompaction`). `id` is a UUID,
    /// sidebar title or `name:<8hex>` address, resolved under the caller's
    /// address book like `send_message`; omitted or equal to `from` → the
    /// caller itself. The requester is notified on completion.
    @MainActor
    private func compactTerminal(req: Request, projectID: UUID) throws -> AnyCodable? {
        let fromSessionID = argUUID(req, "from")
        if let sid = fromSessionID, findInProject(sid, projectID: projectID) == nil {
            throw CommandError("sender not in current project")
        }
        let address = req.args?["id"]?.string?.trimmingCharacters(in: .whitespaces) ?? ""
        let targetID: UUID
        if address.isEmpty || UUID(uuidString: address) == fromSessionID {
            guard let sid = fromSessionID else { throw CommandError("id required (no caller session to default to)") }
            targetID = sid
        } else {
            let resolved = try resolveAddressStrict(address, projectID: projectID, callerSessionID: fromSessionID)
            guard let only = resolved.first else { throw CommandError("no terminal matches \(address)") }
            guard resolved.count == 1 else {
                throw CommandError("\(address) matches \(resolved.count) terminals — pass a UUID or name:<8hex> address")
            }
            targetID = only
        }
        guard let target = findInProject(targetID, projectID: projectID) else {
            throw CommandError("\(address) is not a terminal in this project")
        }
        guard target.isClaudeTerminal else {
            throw CommandError("\(target.displayTitle) is a plain shell, not a Claude terminal")
        }
        guard !target.isExternal else {
            throw CommandError("\(target.displayTitle) is hosted outside Orchestrator (orc adopt) — there is no PTY to type /compact into")
        }
        guard let view = target.view, target.isRunning else {
            throw CommandError("\(target.displayTitle) is paused — no Claude is running in it")
        }
        let line = ClaudeCompaction.commandLine(instructions: req.args?["instructions"]?.string)
        compactions.record(target: targetID, requester: fromSessionID)
        ClaudeCompaction.type(line, into: view)
        Log.info("compact_terminal: target=\(targetID.uuidString.prefix(8)) requester=\(fromSessionID?.uuidString.prefix(8) ?? "-") line=\(line.prefix(120))")
        return AnyCodable([
            "status": "queued",
            "target": Self.managerAddress(title: target.displayTitle, sessionID: targetID),
            "command": line,
            "message": "Typed \(line) into \(target.displayTitle). It compacts now if idle, or right after its current turn if busy. You will get a COMPACTED channel message when it finishes.",
        ])
    }

    /// Target finished compacting — tell whoever asked for it.
    @MainActor
    func notifyCompacted(terminalID: UUID, projectID: UUID) {
        let requests = compactions.take(target: terminalID)
        guard !requests.isEmpty, let target = findInProject(terminalID, projectID: projectID) else { return }
        let address = Self.managerAddress(title: target.displayTitle, sessionID: terminalID)
        var notified = Set<UUID>()
        for request in requests {
            guard let requester = request.requester, notified.insert(requester).inserted else { continue }
            deliverFromApp(
                projectID: projectID,
                to: requester,
                fromLabel: address,
                type: "status",
                content: ClaudeCompaction.completionNotice(
                    targetTitle: target.displayTitle,
                    targetAddress: address,
                    isSelf: requester == terminalID
                )
            )
        }
    }

    @MainActor
    public func hasSubscriber(projectID: UUID, sessionID: UUID) -> Bool {
        !(subscriptions[projectID]?[sessionID]?.isEmpty ?? true)
    }

    // MARK: - Run configurations
    //
    // Read + author surface for `.orchestrator/runs/*.json` plus the
    // sidebar-only `start_run` / `stop_run` control levers. The MCP layer
    // re-exposes the read + author tools only — `start_run` / `stop_run`
    // are intentionally NOT relayed (PRD FR-13: agents observe, humans
    // drive).

    @MainActor
    private func listRuns(req: Request, connection: ClientConnection) throws -> AnyCodable? {
        let path = try resolveProjectRoot(req, connection: connection)
        let configs = runConfigStore.list(inProject: path)
        let checkout = runCheckout(req, projectRoot: path)
        let entries: [[String: Any]] = configs.map { cfg in
            let live = store.runSession(forProjectRoot: path, configName: cfg.name, checkout: checkout)
            let (statusStr, exitCode) = Self.runStatusFields(live?.status ?? .idle)
            var entry: [String: Any] = [
                "id": cfg.id.uuidString,
                "name": cfg.name,
                "command": cfg.command,
                "status": statusStr,
            ]
            if let exitCode { entry["exit_code"] = Int(exitCode) }
            if let cwd = cfg.cwd { entry["cwd"] = cwd }
            return entry
        }
        return AnyCodable(["project_path": path, "checkout": checkout ?? path, "runs": entries])
    }

    @MainActor
    private func readRun(req: Request, connection: ClientConnection) throws -> AnyCodable? {
        let path = try resolveProjectRoot(req, connection: connection)
        guard let name = req.args?["name"]?.string, !name.isEmpty else {
            throw CommandError("name required")
        }
        let cfg: RunConfig
        do {
            cfg = try runConfigStore.read(projectRoot: path, name: name)
        } catch {
            throw CommandError("run config '\(name)' not found at \(path)/.orchestrator/runs")
        }
        return AnyCodable([
            "project_path": path,
            "run": Self.runConfigDict(cfg),
        ])
    }

    @MainActor
    private func createRun(req: Request, connection: ClientConnection) throws -> AnyCodable? {
        let path = try resolveProjectRoot(req, connection: connection)
        guard let name = req.args?["name"]?.string, !name.isEmpty else {
            throw CommandError("name required")
        }
        guard let command = req.args?["command"]?.string, !command.isEmpty else {
            throw CommandError("command required")
        }
        let cwd = req.args?["cwd"]?.string
        let env = Self.envFromArgs(req.args?["env"])
        let envSet = req.args?["env_set"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let cfg = RunConfig(name: name, command: command, cwd: cwd, env: env, envSet: envSet)
        let ref: RunConfigRef
        do {
            ref = try runConfigStore.create(projectRoot: path, config: cfg)
        } catch let e as RunConfigError {
            throw CommandError(e.errorDescription ?? "\(e)")
        }
        return AnyCodable([
            "project_path": path,
            "name": ref.name,
            "filename": ref.filename,
            "path": ref.url.path,
            "run": Self.runConfigDict(cfg),
        ])
    }

    @MainActor
    private func updateRun(req: Request, connection: ClientConnection) throws -> AnyCodable? {
        let path = try resolveProjectRoot(req, connection: connection)
        guard let name = req.args?["name"]?.string, !name.isEmpty else {
            throw CommandError("name required")
        }
        var existing: RunConfig
        do {
            existing = try runConfigStore.read(projectRoot: path, name: name)
        } catch {
            throw CommandError("run config '\(name)' not found at \(path)/.orchestrator/runs")
        }

        // Patch fields. `new_name` is handled last via rename so partial
        // failure on the body update doesn't strand a half-renamed file.
        if let cmd = req.args?["command"]?.string { existing.command = cmd }
        if let cwdArg = req.args?["cwd"] {
            existing.cwd = cwdArg.string
        }
        if let envArg = req.args?["env"] {
            existing.env = Self.envFromArgs(envArg)
        }
        if let setArg = req.args?["env_set"] {
            existing.envSet = setArg.string.flatMap { $0.isEmpty ? nil : $0 }
        }

        let newName = req.args?["new_name"]?.string
        let finalRef: RunConfigRef
        if let newName, !newName.isEmpty, newName != name {
            // Rename writes the destination file (with the new name baked in
            // by `RunConfigStore.rename`) and removes the source on success,
            // so we follow up with `update` against the new filename to
            // persist any field patches captured above.
            do {
                _ = try runConfigStore.rename(projectRoot: path, oldName: name, newName: newName)
            } catch let e as RunConfigError {
                throw CommandError(e.errorDescription ?? "\(e)")
            }
            existing.name = newName
            do {
                finalRef = try runConfigStore.update(projectRoot: path, config: existing)
            } catch let e as RunConfigError {
                throw CommandError(e.errorDescription ?? "\(e)")
            }
        } else {
            do {
                finalRef = try runConfigStore.update(projectRoot: path, config: existing)
            } catch let e as RunConfigError {
                throw CommandError(e.errorDescription ?? "\(e)")
            }
        }
        return AnyCodable([
            "project_path": path,
            "name": finalRef.name,
            "filename": finalRef.filename,
            "path": finalRef.url.path,
            "run": Self.runConfigDict(existing),
        ])
    }

    @MainActor
    private func deleteRun(req: Request, connection: ClientConnection) throws -> AnyCodable? {
        let path = try resolveProjectRoot(req, connection: connection)
        guard let name = req.args?["name"]?.string, !name.isEmpty else {
            throw CommandError("name required")
        }
        do {
            try runConfigStore.delete(projectRoot: path, name: name)
        } catch let e as RunConfigError {
            throw CommandError(e.errorDescription ?? "\(e)")
        }
        // PRD: deleting the config file has no effect on a running process;
        // the in-memory RunSession survives until the user dismisses it or
        // it exits, but a future restart will fail to find the config.
        return AnyCodable(["deleted": true])
    }

    @MainActor
    private func startRun(req: Request, connection: ClientConnection) throws -> AnyCodable? {
        let path = try resolveProjectRoot(req, connection: connection)
        guard let name = req.args?["name"]?.string, !name.isEmpty else {
            throw CommandError("name required")
        }
        let cfg: RunConfig
        do {
            cfg = try runConfigStore.read(projectRoot: path, name: name)
        } catch {
            throw CommandError("run config '\(name)' not found at \(path)/.orchestrator/runs")
        }
        let run: RunSession
        do {
            run = try store.startRun(projectRoot: path, config: cfg, checkout: runCheckout(req, projectRoot: path),
                                     remember: false)
        } catch let e as RunConfigError {
            throw CommandError(e.errorDescription ?? "\(e)")
        }
        let (statusStr, exitCode) = Self.runStatusFields(run.status)
        var payload: [String: Any] = ["name": name, "status": statusStr]
        if let exitCode { payload["exit_code"] = Int(exitCode) }
        return AnyCodable(payload)
    }

    @MainActor
    private func stopRun(req: Request, connection: ClientConnection) throws -> AnyCodable? {
        let path = try resolveProjectRoot(req, connection: connection)
        guard let name = req.args?["name"]?.string, !name.isEmpty else {
            throw CommandError("name required")
        }
        let checkout = runCheckout(req, projectRoot: path)
        store.stopRun(projectRoot: path, configName: name, checkout: checkout)
        let live = store.runSession(forProjectRoot: path, configName: name, checkout: checkout)
        let (statusStr, exitCode) = Self.runStatusFields(live?.status ?? .idle)
        var payload: [String: Any] = ["name": name, "status": statusStr]
        if let exitCode { payload["exit_code"] = Int(exitCode) }
        return AnyCodable(payload)
    }

    @MainActor
    private func tailRunOutput(req: Request, connection: ClientConnection) throws -> AnyCodable? {
        let path = try resolveProjectRoot(req, connection: connection)
        guard let name = req.args?["name"]?.string, !name.isEmpty else {
            throw CommandError("name required")
        }
        // Validate that the config exists on disk so a typo gets a clear
        // error rather than silently returning the idle/empty shape.
        do {
            _ = try runConfigStore.read(projectRoot: path, name: name)
        } catch {
            throw CommandError("run config '\(name)' not found at \(path)/.orchestrator/runs")
        }
        let requestedLines = req.args?["lines"]?.int ?? 100
        let cappedLines = max(0, min(requestedLines, RunSession.maxBufferLines))

        guard let run = store.runSession(forProjectRoot: path, configName: name, checkout: runCheckout(req, projectRoot: path)) else {
            // Idle / never-started: empty buffer, idle status, no exit code.
            return AnyCodable(["lines": [String](), "status": "idle"])
        }
        let lines = run.tailLines(cappedLines)
        let (statusStr, exitCode) = Self.runStatusFields(run.status)
        var payload: [String: Any] = ["lines": lines, "status": statusStr]
        if let exitCode { payload["exit_code"] = Int(exitCode) }
        return AnyCodable(payload)
    }

    @MainActor
    private func searchRunOutput(req: Request, connection: ClientConnection) throws -> AnyCodable? {
        let path = try resolveProjectRoot(req, connection: connection)
        guard let pattern = req.args?["pattern"]?.string, !pattern.isEmpty else {
            throw CommandError("pattern required")
        }
        let useRegex = req.args?["regex"]?.bool ?? false
        let requestedMax = req.args?["max_matches"]?.int ?? 100
        // Per PRD: cap at 100 regardless of caller request (the runtime
        // ceiling — the default is 100 anyway, this protects against a
        // misbehaving caller asking for more than the buffer can serve).
        let cap = max(1, min(requestedMax, 100))

        let regex: NSRegularExpression?
        if useRegex {
            do {
                regex = try NSRegularExpression(pattern: pattern)
            } catch {
                throw CommandError("invalid regex: \(error.localizedDescription)")
            }
        } else {
            regex = nil
        }

        // Resolve the run scope: a single config when `name` is provided,
        // otherwise every RunSession in this project (running or failure-
        // stuck both — a torn-down RunSession is .idle with an empty
        // buffer and contributes no matches).
        var targets: [RunSession] = []
        if let name = req.args?["name"]?.string, !name.isEmpty {
            // Validate the named config exists; mirrors `tail_run_output`.
            do {
                _ = try runConfigStore.read(projectRoot: path, name: name)
            } catch {
                throw CommandError("run config '\(name)' not found at \(path)/.orchestrator/runs")
            }
            if let r = store.runSession(forProjectRoot: path, configName: name, checkout: runCheckout(req, projectRoot: path)) {
                targets = [r]
            }
        } else {
            targets = store.runs.filter { $0.projectRoot == path }
        }

        var matches: [[String: Any]] = []
        outer: for run in targets {
            let lines = run.allBufferLines()
            for (idx, line) in lines.enumerated() {
                let isMatch: Bool
                if let regex {
                    let range = NSRange(location: 0, length: (line as NSString).length)
                    isMatch = regex.firstMatch(in: line, options: [], range: range) != nil
                } else {
                    isMatch = line.contains(pattern)
                }
                if isMatch {
                    matches.append([
                        "run_name": run.configName,
                        "line_number": idx + 1,
                        "line": line,
                    ])
                    if matches.count >= cap { break outer }
                }
            }
        }

        return AnyCodable(["matches": matches])
    }

    /// Map a `RunStatus` to the stable JSON wire string + optional exit
    /// code. Used by every run command that reports a status. Keep the
    /// strings in sync with the MCP tool descriptions.
    private static func runStatusFields(_ status: RunStatus) -> (String, Int32?) {
        switch status {
        case .idle: return ("idle", nil)
        case .starting: return ("starting", nil)
        case .running: return ("running", nil)
        case .exitedZero: return ("exited_zero", 0)
        case .exitedNonZero(let code): return ("exited_nonzero", code)
        }
    }

    private static func runConfigDict(_ cfg: RunConfig) -> [String: Any] {
        var d: [String: Any] = [
            "id": cfg.id.uuidString,
            "name": cfg.name,
            "command": cfg.command,
        ]
        if let cwd = cfg.cwd { d["cwd"] = cwd }
        if let env = cfg.env { d["env"] = env }
        if let envSet = cfg.envSet { d["env_set"] = envSet }
        return d
    }

    /// Pull a `[String: String]` out of an `env` arg value. Accepts only
    /// dictionaries whose values are strings; everything else collapses to
    /// nil rather than failing the whole call — agents sending a malformed
    /// `env` get the same outcome as omitting it. Explicit `null` clears
    /// the field on update.
    private static func envFromArgs(_ value: AnyCodable?) -> [String: String]? {
        guard let value else { return nil }
        if value.value is NSNull { return nil }
        guard let raw = value.dict else { return nil }
        var out: [String: String] = [:]
        for (k, v) in raw {
            if let s = v as? String { out[k] = s }
        }
        return out.isEmpty ? nil : out
    }

    // MARK: - Helpers

    func argUUID(_ req: Request, _ key: String) -> UUID? {
        if let s = req.args?[key]?.string { return UUID(uuidString: s) }
        return nil
    }

    /// Look up a session by id, but only return it if it belongs to the
    /// given project. Enforces cross-project isolation at lookup time.
    @MainActor
    func findInProject(_ id: UUID, projectID: UUID) -> TerminalSession? {
        guard let session = store.findSession(id) else { return nil }
        return session.projectID == projectID ? session : nil
    }

    /// Resolve an address (UUID, `name:<8hex>` or displayTitle) to a set of
    /// session IDs, restricted to the given project. An explicit UUID that
    /// points at a session in a different project is REJECTED (PRD US-003).
    ///
    /// Inside the project every terminal can reach every other one, across
    /// worktrees. A UUID or `name:<8hex>` reaches its terminal directly. A
    /// name is matched first in the caller's **neighbourhood**
    /// (`neighbourhood(of:)`), and project-wide only when nothing there
    /// carries it, so two managers that each spawned a `backend` still
    /// reach their own.
    @MainActor
    func resolveAddressStrict(_ address: String, projectID: UUID, callerSessionID: UUID? = nil) throws -> [UUID] {
        // App-side manager inboxes (e.g. PR review) are reachable from
        // any worker in the project.
        if let inbox = virtualInbox(matching: address, projectID: projectID) {
            return [inbox]
        }

        if let uuid = UUID(uuidString: address) {
            guard let session = store.findSession(uuid) else {
                return []
            }
            if session.projectID != projectID {
                throw CommandError("agent not in current project")
            }
            return [uuid]
        }

        var everyone: [TerminalSession] = []
        func walk(_ list: [TerminalSession]) {
            for s in list {
                everyone.append(s)
                walk(s.children)
            }
        }
        walk(store.findRoot(projectID)?.children ?? [])

        // `name:<8hex>` — the `managerAddress` shape every `from` label
        // and `{{MANAGER_ADDRESS}}` carries. Resolve by uuid prefix so a
        // worker can feed a `from` label straight back into `to`.
        if let colon = address.lastIndex(of: ":") {
            let hex = address[address.index(after: colon)...].uppercased()
            if hex.count == 8, hex.allSatisfy({ $0.isHexDigit }),
               let hit = everyone.first(where: { $0.id.uuidString.hasPrefix(hex) }) {
                return [hit.id]
            }
        }

        // Name (displayTitle) match: the caller's neighbourhood first.
        let named = everyone.filter { $0.displayTitle == address }
        if let cid = callerSessionID, let caller = findInProject(cid, projectID: projectID) {
            let near = neighbourhood(of: caller)
            let nearby = named.filter { near.contains($0.id) }
            if !nearby.isEmpty { return nearby.map(\.id) }
        }
        return named.map(\.id)
    }

    /// The terminals a caller's names resolve to first: its subtree, its
    /// ancestors, and its worktree clique — everything under the topmost
    /// session of its worktree (climb `parent` while `worktreePath` stays
    /// the same; workers spawned into their manager's worktree are stamped
    /// with that path too).
    @MainActor
    private func neighbourhood(of caller: TerminalSession) -> Set<UUID> {
        var ids: Set<UUID> = []
        func collect(_ list: [TerminalSession]) {
            for s in list {
                ids.insert(s.id)
                collect(s.children)
            }
        }
        collect(caller.children)
        var cursor = caller.parent
        while let a = cursor {
            ids.insert(a.id)
            cursor = a.parent
        }
        var worktreeAncestor: TerminalSession? = nil
        if caller.worktreePath != nil {
            worktreeAncestor = caller
        } else {
            var cursor = caller.parent
            while let a = cursor {
                if a.worktreePath != nil { worktreeAncestor = a; break }
                cursor = a.parent
            }
        }
        while let root = worktreeAncestor, let up = root.parent,
              up.worktreePath == root.worktreePath {
            worktreeAncestor = up
        }
        if let root = worktreeAncestor {
            ids.insert(root.id)
            collect(root.children)
        }
        return ids
    }

    @MainActor
    private func snapshot(projectID: UUID) -> [[String: Any]] {
        func walk(_ list: [TerminalSession]) -> [[String: Any]] {
            list.map { s in
                var entry = sessionDict(s)
                entry["children"] = walk(s.children)
                return entry
            }
        }
        guard let root = store.findRoot(projectID) else { return [] }
        var entry: [String: Any] = [
            "id": root.id.uuidString,
            "title": root.displayTitle,
            "cwd": root.cwd,
            "kind": "root",
        ]
        entry["children"] = walk(root.children)
        return [entry]
    }

    @MainActor
    private func allAgents(projectID: UUID) -> [[String: Any]] {
        var out: [[String: Any]] = []
        let projectSubs = subscriptions[projectID] ?? [:]
        func walk(_ list: [TerminalSession]) {
            for s in list {
                let hasSub = !(projectSubs[s.id]?.isEmpty ?? true)
                var dict: [String: Any] = [
                    "id": s.id.uuidString,
                    "title": s.displayTitle,
                    "is_running": s.isRunning,
                    "has_subscriber": hasSub,
                    "kind": "terminal",
                ]
                if let cwd = s.cwd { dict["cwd"] = cwd }
                out.append(dict)
                walk(s.children)
            }
        }
        guard let root = store.findRoot(projectID) else { return [] }
        walk(root.children)
        return out
    }

    @MainActor
    private func sessionDict(_ s: TerminalSession) -> [String: Any] {
        var dict: [String: Any] = [
            "id": s.id.uuidString,
            "title": s.displayTitle,
            "is_running": s.isRunning,
            "kind": "terminal",
        ]
        if let cwd = s.cwd { dict["cwd"] = cwd }
        if let parent = s.parent { dict["parent"] = parent.id.uuidString }
        if let agent = s.agent, !agent.isEmpty { dict["agent"] = agent }
        if let model = s.model, !model.isEmpty { dict["model"] = model }
        if let effort = s.effort, !effort.isEmpty { dict["effort"] = effort }
        if s.isClaudeTerminal { dict["engine"] = s.engine.rawValue }
        if s.queuedMessageCount > 0 { dict["queued_messages"] = s.queuedMessageCount }
        if s.isExternal { dict["external"] = true }
        // Which account the Claude runs on — only once it has been launched
        // (the profile is stamped at spawn). Absent = master `~/.claude`.
        if s.kind == .claude, let dir = s.claudeConfigDir,
           let profile = ClaudeProfileStore.shared.profiles.first(where: { $0.configDir == dir }) {
            dict["claude_profile"] = profile.name
        }
        // Name only: variable values never leave the app.
        if let envSet = store.envSetName(of: s) { dict["env_set"] = envSet }
        return dict
    }
}

public struct CommandError: Error {
    public let message: String
    public init(_ message: String) { self.message = message }
}

// MARK: - Listener

/// One AF_UNIX listener per project. Owns the bind/listen/accept loop for a
/// single socket path and funnels accepted fds into `onAccept`, which the
/// `ControlServer` uses to build `ClientConnection`s stamped with this
/// listener's project id.
public final class Listener {
    public let projectID: UUID
    public let socketPath: String
    private let queue: DispatchQueue
    private var serverFd: Int32 = -1
    private var acceptSource: DispatchSourceRead?

    public var onAccept: ((Int32) -> Void)?

    public init(projectID: UUID, socketPath: String, queue: DispatchQueue) {
        self.projectID = projectID
        self.socketPath = socketPath
        self.queue = queue
    }

    /// Returns true on success. Logs + returns false on any failure so the
    /// caller can drop the listener without trying to accept on a bad fd.
    public func start() -> Bool {
        unlink(socketPath)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            Log.info("Listener socket() failed for \(socketPath): \(String(cString: strerror(errno)))")
            return false
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < maxLen else {
            Log.info("Listener: socket path too long: \(socketPath)")
            close(fd)
            return false
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cptr in
                for (i, b) in pathBytes.enumerated() { cptr[i] = CChar(bitPattern: b) }
                cptr[pathBytes.count] = 0
            }
        }

        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bindRC = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, size)
            }
        }
        guard bindRC == 0 else {
            Log.info("Listener bind() failed for \(socketPath): \(String(cString: strerror(errno)))")
            close(fd)
            return false
        }
        chmod(socketPath, 0o600)

        guard Darwin.listen(fd, 16) == 0 else {
            Log.info("Listener listen() failed for \(socketPath): \(String(cString: strerror(errno)))")
            close(fd)
            return false
        }

        self.serverFd = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptOne() }
        source.setCancelHandler { [weak self] in
            guard let self else { return }
            if self.serverFd >= 0 {
                close(self.serverFd)
                self.serverFd = -1
            }
        }
        source.resume()
        self.acceptSource = source
        return true
    }

    public func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        // Remove the socket file so a subsequent reopen doesn't hit EADDRINUSE.
        unlink(socketPath)
    }

    private func acceptOne() {
        let client = Darwin.accept(serverFd, nil, nil)
        guard client >= 0 else {
            Log.info("Listener accept() failed: \(String(cString: strerror(errno)))")
            return
        }
        onAccept?(client)
    }
}

// MARK: - ClientConnection

public final class ClientConnection {
    public let fd: Int32
    public let queue: DispatchQueue
    /// Project context stamped at accept time — immutable for the life of
    /// the connection. Never read from the wire.
    public let projectID: UUID
    public var onLine: ((Data) -> Void)?
    public var onClose: (() -> Void)?

    private var io: DispatchIO?
    private var buffer = Data()
    private var closed = false

    public init(fd: Int32, queue: DispatchQueue, projectID: UUID) {
        self.fd = fd
        self.queue = queue
        self.projectID = projectID
    }

    public func start() {
        let io = DispatchIO(type: .stream, fileDescriptor: fd, queue: queue) { [weak self] _ in
            guard let self else { close(self?.fd ?? -1); return }
            close(self.fd)
            if !self.closed {
                self.closed = true
                self.onClose?()
            }
        }
        self.io = io
        io.setLimit(lowWater: 1)
        io.read(offset: 0, length: Int.max, queue: queue) { [weak self] done, data, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.consume(data: Data(data))
            }
            if error != 0 || done {
                self.io?.close()
            }
        }
    }

    /// Close this connection synchronously — used when its project's listener
    /// is torn down mid-run. Triggers `onClose` via the DispatchIO cleanup
    /// handler.
    public func closeForcefully() {
        io?.close(flags: .stop)
    }

    private func consume(data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            if !line.isEmpty { onLine?(line) }
        }
    }

    public func writeResponse(_ response: Response) {
        guard let data = try? JSONEncoder().encode(response) else { return }
        writeRaw(data)
    }

    public func writeEvent(_ event: Event) {
        guard let data = try? JSONEncoder().encode(event) else { return }
        writeRaw(data)
    }

    private func writeRaw(_ data: Data) {
        // Route writes through DispatchIO so backpressure is handled.
        // The previous raw `Darwin.send` loop dropped the tail of any
        // response large enough to exceed the kernel's send buffer.
        var out = data
        out.append(0x0A)
        let dispatchData = out.withUnsafeBytes { raw -> DispatchData in
            DispatchData(bytes: raw)
        }
        guard let io = self.io else { return }
        io.write(offset: 0, data: dispatchData, queue: queue) { _, _, _ in }
    }
}


extension ControlServer {
    /// Agent-facing shape of one reminder's fields (create / update).
    /// `note`/`recurrence` accept `""` / `"none"` to clear.
    static func reminderFields(_ args: [String: AnyCodable]) throws -> ReminderStore.Fields {
        var f = ReminderStore.Fields()
        if let t = args["title"]?.string { f.title = t }
        if let n = args["note"]?.string { f.note = .some(n.isEmpty ? nil : n) }
        if let d = args["due"]?.string, !d.isEmpty { f.due = try ReminderDates.parse(d).date }
        if let c = args["completed"]?.bool { f.completed = c }
        if let raw = args["pre_alerts"]?.value as? [Any] {
            f.preAlerts = try raw.map { item -> Int in
                if let s = item as? String { return try ReminderOffset.parse(s) }
                if let n = item as? Int { return max(0, -n) }
                throw ReminderError("pre_alerts entries must be strings like -1w, -2d, -1d, -3h, -15m or 0")
            }
        }
        if let v = args["recurrence"]?.value {
            if let s = v as? String {
                guard s.isEmpty || s.lowercased() == "none" else {
                    throw ReminderError("recurrence must be an object {frequency, interval?, days_of_week?, until?, count?} or \"none\"")
                }
                f.recurrence = .some(nil)
            } else if let d = v as? [String: Any] {
                f.recurrence = .some(try parseRecurrence(d))
            } else {
                throw ReminderError("recurrence must be an object or \"none\"")
            }
        }
        return f
    }

    static func parseRecurrence(_ d: [String: Any]) throws -> ReminderRecurrence {
        guard let fq = (d["frequency"] as? String)?.lowercased(),
              let frequency = ReminderRecurrence.Frequency(rawValue: fq) else {
            throw ReminderError("recurrence.frequency must be daily, weekly, monthly, or yearly")
        }
        let interval = (d["interval"] as? Int) ?? Int((d["interval"] as? Double) ?? 1)
        var days: [Int]?
        if let raw = d["days_of_week"] as? [Any], !raw.isEmpty {
            let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
            days = try raw.map { item -> Int in
                if let n = item as? Int, (1...7).contains(n) { return n }
                if let s = (item as? String)?.lowercased(), let i = names.firstIndex(where: { $0.hasPrefix(String(s.prefix(3))) }) { return i + 1 }
                throw ReminderError("recurrence.days_of_week entries must be weekday names (monday…) or 1–7 (1 = Sunday)")
            }
        }
        var until: String?
        if let u = d["until"] as? String, !u.isEmpty {
            let (date, hasTime) = try ReminderDates.parse(u)
            // Date-only until means "through that whole day".
            until = AlarmDates.string(hasTime ? date : Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: date))!)
        }
        let count = (d["count"] as? Int) ?? (d["count"] as? Double).map(Int.init)
        return ReminderRecurrence(frequency: frequency, interval: max(1, interval), daysOfWeek: days, until: until, count: count)
    }

    @MainActor static func reminderDict(_ r: Reminder) -> [String: Any] {
        let now = Date()
        var d: [String: Any] = [
            "id": r.id,
            "title": r.title,
            "due": r.dueAt,
            "pre_alerts": r.preAlerts.map(ReminderOffset.string),
            "completed": r.completed,
            "created_at": r.createdAt,
            "updated_at": r.updatedAt,
        ]
        if let due = r.dueDate { d["due_local"] = ReminderDates.localString(due) }
        if let n = r.note, !n.isEmpty { d["note"] = n }
        if let rec = r.recurrence {
            var rd: [String: Any] = ["frequency": rec.frequency.rawValue, "interval": rec.interval]
            if let days = rec.daysOfWeek, !days.isEmpty { rd["days_of_week"] = days }
            if let u = rec.until { rd["until"] = u }
            if let c = rec.count { rd["count"] = c }
            d["recurrence"] = rd
            if let t = r.completedThrough { d["completed_through"] = t }
        }
        if let next = ReminderSchedule.nextOccurrence(of: r, from: now) {
            d["next_due"] = AlarmDates.string(next)
            d["next_due_local"] = ReminderDates.localString(next)
        }
        d["alerts"] = ReminderStore.shared.liveAlerts(for: r.id).map { rec -> [String: Any] in
            var a: [String: Any] = [
                "id": rec.alert.id,
                "fire_at": rec.alert.fireAt,
                "lead": ReminderOffset.string(rec.alert.offset),
                "status": rec.status,
            ]
            if let f = rec.alert.fireDate { a["fire_at_local"] = ReminderDates.localString(f) }
            if let e = rec.lastError { a["error"] = e }
            if let dn = rec.deviceName { a["device"] = dn }
            return a
        }
        return d
    }
}

/// Sendable weak wrapper so the reaper `Timer` closure can hold the server
/// without capturing the non-Sendable class directly.
private final class WeakServerBox: @unchecked Sendable {
    weak var server: ControlServer?
    init(_ server: ControlServer) { self.server = server }
}

