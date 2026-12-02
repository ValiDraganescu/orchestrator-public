import Foundation

/// Sends an agent terminal's "Up next" prompts, one per finished turn.
///
/// A Stop hook that leaves the agent `.finished` starts a countdown
/// (`PromptQueueRules.countdown`); when it runs out the rules are checked
/// again and the head prompt is typed (bracketed paste + Enter, or key by
/// key for a `/command`). A turn that ends asking something, with background
/// work running, interrupted (Esc), or with the user typing in that terminal
/// holds the queue until the next turn end. Owned by `TerminalStore`, fed
/// from `applyAgentState` and the compaction `SessionStart`.
@MainActor
public final class PromptQueueDispatcher {
    private weak var store: TerminalStore?
    private var countdowns: [UUID: DispatchWorkItem] = [:]
    /// What ended the turn the running countdown is for.
    private var triggers: [UUID: PromptQueueTrigger] = [:]
    /// `systemUptime` when the current turn started (UserPromptSubmit, or
    /// our own send). A keystroke after it means the user typed.
    private var turnStartedAt: [UUID: TimeInterval] = [:]
    /// Agents whose prompt is ready since their last spawn or resume
    /// (`agentReady`). One still `.none` there is idle, not starting up.
    private var readyAgents: Set<UUID> = []

    var countdown: TimeInterval = PromptQueueRules.countdown
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// The terminal's last user keystroke (`systemUptime`).
    var lastKeystroke: (TerminalSession) -> TimeInterval? = { $0.view?.lastUserKeystrokeAt }
    /// Types one prompt into the session's PTY; false = nothing to type into.
    var typePrompt: (TerminalSession, QueuedPrompt) -> Bool = PromptQueueDispatcher.typeIntoView

    /// Finds a live session by id (the store's tree; tests swap it).
    var resolve: (UUID) -> TerminalSession?

    init(store: TerminalStore?) {
        self.store = store
        resolve = { [weak store] id in store?.findSession(id) }
    }

    // MARK: - Editing

    /// Adds `text` (trimmed; empty is ignored) to the end, or the front.
    @discardableResult
    public func add(_ text: String, to session: TerminalSession, atFront: Bool = false) -> QueuedPrompt? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let item = QueuedPrompt(text: trimmed)
        if atFront { session.promptQueue.insert(item, at: 0) } else { session.promptQueue.append(item) }
        changed(session)
        // An idle agent nobody is talking to: the queue can start now
        // instead of waiting for a turn that won't come. That includes a
        // fresh or resumed agent at its ready prompt that was never prompted.
        if session.promptQueue.count == 1, countdowns[session.id] == nil {
            if session.activity == .finished {
                evaluate(session, trigger: .stop)
            } else if session.activity == .none, readyAgents.contains(session.id) {
                evaluate(session, trigger: .ready)
            }
        }
        return item
    }

    public func update(_ id: UUID, text: String, in session: TerminalSession) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let i = session.promptQueue.firstIndex(where: { $0.id == id }) else { return }
        if trimmed.isEmpty { session.promptQueue.remove(at: i) } else { session.promptQueue[i].text = trimmed }
        changed(session)
    }

    public func remove(_ id: UUID, from session: TerminalSession) {
        session.promptQueue.removeAll { $0.id == id }
        changed(session)
    }

    public func move(fromOffsets source: IndexSet, toOffset destination: Int, in session: TerminalSession) {
        session.promptQueue.move(fromOffsets: source, toOffset: destination)
        changed(session)
    }

    /// Moves one item to `index` (clamped).
    public func move(_ id: UUID, to index: Int, in session: TerminalSession) {
        guard let from = session.promptQueue.firstIndex(where: { $0.id == id }) else { return }
        let item = session.promptQueue.remove(at: from)
        session.promptQueue.insert(item, at: max(0, min(index, session.promptQueue.count)))
        changed(session)
    }

    public func clear(_ session: TerminalSession) {
        session.promptQueue.removeAll()
        changed(session)
    }

    public func setPaused(_ paused: Bool, _ session: TerminalSession) {
        session.promptQueuePaused = paused
        if paused {
            cancelCountdown(session, hold: .paused)
        } else if session.promptQueueHold == .paused {
            session.promptQueueHold = nil
            if session.activity == .finished { evaluate(session, trigger: .stop) }
        }
        store?.scheduleSave()
    }

    /// The user cancelled the countdown: hold until the next turn end.
    public func cancelCountdown(_ session: TerminalSession) {
        cancelCountdown(session, hold: .cancelled)
    }

    /// Type `id` (default: the head) now, whatever the agent is doing.
    @discardableResult
    public func sendNow(_ session: TerminalSession, id: UUID? = nil) -> Bool {
        guard let item = id.flatMap({ id in session.promptQueue.first { $0.id == id } }) ?? session.promptQueue.first
        else { return false }
        return send(item, to: session)
    }

    // MARK: - Hooks

    /// One hook landed and `activity` moved from `previous`.
    func agentStateChanged(_ session: TerminalSession, event: AgentStateEvent, previous: AgentActivity) {
        switch event.hookEvent {
        case "UserPromptSubmit":
            turnStartedAt[session.id] = now()
            cancelCountdown(session, hold: nil)
        case "Stop", "StopFailure":
            evaluate(session, trigger: .stop)
        case "Notification" where event.notificationType == "idle_prompt":
            // Esc ends a turn without a Stop; `idle_prompt` is what turns
            // `.working` into `.finished` then. The user took over.
            if previous == .working, session.activity == .finished, !session.promptQueue.isEmpty {
                cancelCountdown(session, hold: .interrupted)
            }
        default:
            // Back at work (a dialog answered, a background task resumed
            // the agent): the turn's own Stop decides again.
            if session.activity == .working { cancelCountdown(session, hold: nil) }
        }
    }

    /// `SessionStart(source: compact)`: compaction ended without a Stop.
    func compacted(_ session: TerminalSession) {
        guard countdowns[session.id] == nil else { return }
        evaluate(session, trigger: .compacted)
    }

    /// The agent is starting (spawn, resume, relaunch): not ready until
    /// `agentReady` says so.
    func agentStarting(_ session: TerminalSession) {
        readyAgents.remove(session.id)
    }

    /// The agent's prompt is ready after a spawn or resume. A fresh agent
    /// never ends a turn until someone prompts it, so this is the turn end
    /// a prompt queued for it waits for.
    func agentReady(_ session: TerminalSession) {
        readyAgents.insert(session.id)
        guard countdowns[session.id] == nil else { return }
        evaluate(session, trigger: .ready)
    }

    func forget(_ sessionID: UUID) {
        readyAgents.remove(sessionID)
        countdowns.removeValue(forKey: sessionID)?.cancel()
        triggers[sessionID] = nil
        turnStartedAt[sessionID] = nil
    }

    // MARK: - Internals

    private func evaluate(_ session: TerminalSession, trigger: PromptQueueTrigger) {
        guard !session.promptQueue.isEmpty else {
            cancelCountdown(session, hold: nil)
            return
        }
        if let hold = currentHold(session, trigger: trigger) {
            cancelCountdown(session, hold: hold)
            return
        }
        countdowns.removeValue(forKey: session.id)?.cancel()
        triggers[session.id] = trigger
        session.promptQueueHold = nil
        session.promptQueueSendAt = Date().addingTimeInterval(countdown)
        let id = session.id
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.fire(id) }
        }
        countdowns[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + countdown, execute: work)
    }

    /// The countdown ran out: check again, then send the head.
    func fire(_ sessionID: UUID) {
        countdowns[sessionID] = nil
        guard let session = resolve(sessionID) else { return }
        session.promptQueueSendAt = nil
        let trigger = triggers.removeValue(forKey: sessionID) ?? .stop
        guard let head = session.promptQueue.first else { return }
        if let hold = currentHold(session, trigger: trigger) {
            session.promptQueueHold = hold
            return
        }
        guard session.engine == .claude || session.agentPromptReady, session.claudeReadyHandler == nil else {
            session.promptQueueHold = .busy
            return
        }
        send(head, to: session)
    }

    private func currentHold(_ session: TerminalSession, trigger: PromptQueueTrigger) -> PromptQueueHold? {
        PromptQueueRules.hold(
            trigger: trigger,
            activity: session.activity,
            isRunning: session.isRunning,
            paused: session.promptQueuePaused,
            userTypedDuringTurn: userTyped(session)
        )
    }

    private func userTyped(_ session: TerminalSession) -> Bool {
        guard let key = lastKeystroke(session) else { return false }
        if let started = turnStartedAt[session.id] { return key > started }
        // Turn start unknown (relaunch, hooks missed): typing in the last
        // few seconds still means someone is at that prompt.
        return now() - key < TypedInbox.userTypingGrace
    }

    @discardableResult
    private func send(_ item: QueuedPrompt, to session: TerminalSession) -> Bool {
        guard session.isRunning, typePrompt(session, item) else { return false }
        countdowns.removeValue(forKey: session.id)?.cancel()
        triggers[session.id] = nil
        session.promptQueue.removeAll { $0.id == item.id }
        session.promptQueueSendAt = nil
        session.promptQueueHold = nil
        // Busy until the hooks say otherwise, like `TypedInbox`: nothing
        // else may type into the turn this prompt starts.
        turnStartedAt[session.id] = now()
        session.activity = .working
        store?.scheduleSave()
        return true
    }

    private func cancelCountdown(_ session: TerminalSession, hold: PromptQueueHold?) {
        countdowns.removeValue(forKey: session.id)?.cancel()
        triggers[session.id] = nil
        session.promptQueueSendAt = nil
        session.promptQueueHold = session.promptQueue.isEmpty ? nil : hold
    }

    private func changed(_ session: TerminalSession) {
        if session.promptQueue.isEmpty { cancelCountdown(session, hold: nil) }
        store?.scheduleSave()
    }

    private static func typeIntoView(_ session: TerminalSession, _ item: QueuedPrompt) -> Bool {
        guard let view = session.view else { return false }
        if item.isSlashCommand {
            ClaudeCompaction.type(item.text.trimmingCharacters(in: .whitespacesAndNewlines), into: view)
        } else {
            view.feedInput(item.text, submit: true)
        }
        return true
    }
}
