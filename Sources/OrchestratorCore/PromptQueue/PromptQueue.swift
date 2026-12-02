import Foundation

/// One prompt waiting in an agent terminal's "Up next" queue. Persisted on
/// the session (`PersistedSessionV5.promptQueue`), so a relaunch keeps it.
public struct QueuedPrompt: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var text: String
    public var createdAt: Date

    public init(id: UUID = UUID(), text: String, createdAt: Date = Date()) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
    }

    /// A one-line `/command` is typed key by key, like `ClaudeCompaction`:
    /// Claude Code treats a bracketed paste as text, not as a command.
    public var isSlashCommand: Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("/") && !t.contains("\n")
    }
}

/// Why the head of the queue is not going out. Shown under the queue.
public enum PromptQueueHold: Equatable, Sendable {
    case paused
    case notRunning
    /// The turn is still going (or a typed prompt hasn't been answered yet).
    case busy
    /// The turn ended on a question, a permission / plan dialog or an error.
    case askedSomething
    /// The turn ended with tests / a build / a subagent still running.
    case backgroundWork
    /// The user typed into this terminal during or after the turn: they may
    /// have a draft at the prompt, or queued a message in Claude Code itself.
    case userTyped
    /// The turn was interrupted (Esc): no Stop fired, the user took over.
    case interrupted
    /// The user cancelled the countdown.
    case cancelled

    public var label: String {
        switch self {
        case .paused: return "Paused"
        case .notRunning: return "Waiting for the agent to run"
        case .busy: return "Waiting for the turn to end"
        case .askedSomething: return "Holding: the agent is waiting for your answer"
        case .backgroundWork: return "Holding: background work is still running"
        case .userTyped: return "Holding: you typed in this terminal"
        case .interrupted: return "Holding: the turn was interrupted"
        case .cancelled: return "Holding: countdown cancelled"
        }
    }
}

/// What ended a turn, as far as the queue is concerned.
public enum PromptQueueTrigger: Equatable, Sendable {
    /// The Stop hook (Claude Code or Grok Build).
    case stop
    /// `SessionStart` with `source: compact`: compaction fires no Stop.
    case compacted
    /// The agent's prompt became ready after a spawn or resume (Claude: the
    /// TUI-ready matcher; Grok: its SessionStart hook). A fresh agent ends no
    /// turn until someone prompts it, so this is the only turn end it has.
    case ready
}

/// The send rules, pure so every case is a unit test.
public enum PromptQueueRules {
    /// Seconds between the turn ending and the next prompt going out.
    public static let countdown: TimeInterval = 10

    /// nil = send the head item; otherwise why it waits.
    /// - Parameters:
    ///   - activity: the session's activity after the triggering hook.
    ///   - userTypedDuringTurn: a keystroke landed in this terminal after
    ///     the turn started (or after it ended).
    public static func hold(trigger: PromptQueueTrigger,
                            activity: AgentActivity,
                            isRunning: Bool,
                            paused: Bool,
                            userTypedDuringTurn: Bool) -> PromptQueueHold? {
        if paused { return .paused }
        if !isRunning { return .notRunning }
        switch activity {
        case .working: return .busy
        case .background: return .backgroundWork
        case .needsInput: return .askedSomething
        case .none:
            // A fresh / resumed agent nobody prompted: only its prompt
            // becoming ready or a finished compaction counts as a turn end.
            if trigger == .stop { return .busy }
        case .finished: break
        }
        if userTypedDuringTurn { return .userTyped }
        return nil
    }
}
