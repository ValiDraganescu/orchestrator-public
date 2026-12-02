import Foundation

/// What a Team agent is doing right now, from the user's point of view.
/// Driven by Claude Code hooks (`orc agent-state` → `agent_state`), held
/// in memory only: a resumed session starts again at `.none`.
public enum AgentActivity: Equatable, Sendable {
    /// Unknown, or a fresh prompt nobody has used yet.
    case none
    /// A turn is in progress.
    case working
    /// The agent is blocked on the user: a question, a permission or
    /// plan-approval dialog, an MCP input dialog, or a turn that ended
    /// asking something.
    case needsInput(reason: String)
    /// The turn ended but work it started is still running in the
    /// background (a test run, a build, a subagent). Claude picks it up
    /// again when that work ends, so this is in progress, not done. The
    /// labels name what it's waiting on.
    case background(tasks: [String])
    /// The turn ended without asking anything; the agent is idle.
    case finished

    public var needsInput: Bool {
        if case .needsInput = self { return true }
        return false
    }
}

/// One hook firing, as `orc agent-state` relays it.
public struct AgentStateEvent: Sendable {
    public var hookEvent: String
    public var notificationType: String?
    public var toolName: String?
    public var message: String?
    public var lastAssistantMessage: String?
    /// Stop only: Claude Code's `background_tasks` — tasks still running
    /// or pending when the turn ended.
    public var backgroundTasks: [BackgroundTask]
    /// PostToolUse only, for knowledge base analytics (`ControlServer.toolUseObserver`):
    /// the file a file tool touched, or the folder a Grep / Glob searched.
    public var filePath: String?
    /// Grep / Glob: the pattern.
    public var pattern: String?
    /// Bash: the command, relayed only when it contains the text `knowledge`.
    public var command: String?
    /// Bash: the hook's cwd, sent with `command`.
    public var cwd: String?

    public init(hookEvent: String, notificationType: String? = nil, toolName: String? = nil, message: String? = nil, lastAssistantMessage: String? = nil, backgroundTasks: [BackgroundTask] = [], filePath: String? = nil, pattern: String? = nil, command: String? = nil, cwd: String? = nil) {
        self.filePath = filePath
        self.pattern = pattern
        self.command = command
        self.cwd = cwd
        self.hookEvent = hookEvent
        self.notificationType = notificationType
        self.toolName = toolName
        self.message = message
        self.lastAssistantMessage = lastAssistantMessage
        self.backgroundTasks = backgroundTasks
    }
}

/// One entry of the Stop hook's `background_tasks`: `type` is Claude Code's
/// display name ("shell", "subagent", "workflow", "monitor", …).
public struct BackgroundTask: Codable, Equatable, Sendable {
    public var type: String
    public var description: String?
    public var command: String?

    public init(type: String, description: String? = nil, command: String? = nil) {
        self.type = type
        self.description = description
        self.command = command
    }

    /// Short label for tooltips: the description, else the command.
    public var label: String {
        let text = [description, command].lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? type
        return text.count > 80 ? String(text.prefix(79)) + "\u{2026}" : text
    }

    /// Whether the agent is waiting on this to finish its work. A test
    /// run, a build or a subagent is; a dev server, a watcher or a log tail
    /// runs until stopped, so counting it would keep the agent "in
    /// progress" forever. Monitors and Claude's own housekeeping
    /// (dream, auto-mode scan, memory import) aren't work either.
    public var isPendingWork: Bool {
        switch type {
        case "shell": return !Self.looksLikeService(description: description, command: command)
        case "monitor", "dream", "auto-mode scan", "memory import": return false
        default: return true
        }
    }

    private static let servicePatterns: [NSRegularExpression] = [
        #"\b(dev|local|web|api|http|preview|static|mock|backend|frontend)\s+server\b"#,
        #"\bstart(s|ing)?\b[^\n]*\bserver\b"#,
        #"\bserver\b[^\n]*\b(start|run|up)\b"#,
        #"\b(npm|pnpm|yarn|bun)\s+(run\s+)?(dev|start|serve|preview|watch)\b"#,
        #"\b(next|vite|nuxt|astro|remix|turbo)\s+(dev|serve|preview)\b"#,
        #"\b(nodemon|storybook|ngrok|runserver|uvicorn|gunicorn|http\.server|live-server)\b"#,
        #"\b(rails\s+(s|server)|flask\s+run|php\s+-S|caddy\s+run)\b"#,
        #"--watch\b"#,
        #"\btail\s+-[a-zA-Z]*[fF]"#,
        #"\blogs\s+(-f|--follow)\b"#,
        #"\bdocker[- ]compose\s+up\b(?![^\n]*\s-d\b)"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    static func looksLikeService(description: String?, command: String?) -> Bool {
        let text = [description, command].compactMap { $0 }.joined(separator: "\n")
        let range = NSRange(text.startIndex..., in: text)
        return servicePatterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }
}

extension AgentActivity {
    /// Hook events `ClaudeTerminal.ensureProjectHook` subscribes
    /// `orc agent-state` to, with their tool matcher (nil = every tool).
    public static let hookSubscriptions: [(event: String, matcher: String?)] = [
        ("UserPromptSubmit", nil),
        ("Notification", nil),
        ("PreToolUse", "AskUserQuestion|ExitPlanMode"),
        // Every tool: the only signal that a permission prompt was
        // answered and the agent is back at work.
        ("PostToolUse", nil),
        ("Stop", nil),
        ("StopFailure", nil),
    ]

    /// The state after `event`, or nil when the event changes nothing.
    public func applying(_ event: AgentStateEvent) -> AgentActivity? {
        switch event.hookEvent {
        case "UserPromptSubmit", "PostToolUse":
            return .working
        case "PreToolUse":
            switch event.toolName {
            case "AskUserQuestion": return .needsInput(reason: "Asked you a question")
            case "ExitPlanMode": return .needsInput(reason: "Plan ready for review")
            default: return nil
            }
        case "Notification":
            switch event.notificationType {
            case "permission_prompt", "worker_permission_prompt":
                return .needsInput(reason: event.message ?? "Waiting for permission")
            case "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input":
                return .needsInput(reason: event.message ?? "Waiting for your input")
            case "idle_prompt":
                // Claude has sat at its prompt for a minute. An interrupted
                // turn (Esc) fires no Stop, so this is what ends `.working`.
                // `.background` stays: it is waiting on purpose.
                return self == .working ? .finished : nil
            default:
                return nil
            }
        case "Stop":
            if let text = event.lastAssistantMessage, Self.endsWithQuestion(text) {
                return .needsInput(reason: "Asked you a question")
            }
            // The turn ended, but work it started is still running: Claude
            // resumes when that work ends (a new turn, a new Stop), so it
            // isn't done yet.
            let pending = event.backgroundTasks.filter(\.isPendingWork)
            if !pending.isEmpty { return .background(tasks: pending.map(\.label)) }
            return .finished
        case "StopFailure":
            return .needsInput(reason: "Stopped on an error")
        default:
            return nil
        }
    }

    /// Whether a turn's closing text hands the conversation back with a
    /// question: a `?` in its last paragraph, code blocks ignored (a
    /// ternary or a regex is not a question to the user).
    public static func endsWithQuestion(_ text: String) -> Bool {
        var prose = ""
        var inFence = false
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inFence.toggle()
                continue
            }
            if !inFence { prose += line + "\n" }
        }
        let paragraphs = prose
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let last = paragraphs.last else { return false }
        // Inline code spans can hold `?` too.
        let withoutInlineCode = last.split(separator: "`", omittingEmptySubsequences: false)
            .enumerated().filter { $0.offset % 2 == 0 }.map(\.element).joined()
        return withoutInlineCode.contains("?")
    }
}

/// Posted (object: the session's UUID) whenever a session's `activity`
/// changes, so aggregate surfaces (dock badge) recount without observing
/// every session.
public enum AgentActivityChange {
    public static let notification = Notification.Name("orchestrator.agentActivityChanged")
}
