import Foundation

/// A terminal's own choice for the homework check (feature `homework-check`, D2 of its
/// `decisions.md`): Automatic (on while the terminal owns a feature in Discovery, Design or Approval),
/// Always On, or Off. Persisted on the session (`PersistedSessionV5.homeworkCheck`, nil =
/// automatic).
public enum HomeworkCheckOverride: String, Codable, CaseIterable, Sendable {
    case automatic
    case alwaysOn
    case off
}

/// One `homework_check` as the app's main actor saw it: the terminal and what was said.
/// Built on main from lookups only (`init?(session:store:…)`); the check itself runs off main
/// (`ControlServer.homeworkChecker`, installed by `ProjectDocsWiring`).
public struct HomeworkCheckCall: Sendable {
    /// What set the check off.
    public enum Trigger: String, Sendable {
        /// The agent finished a turn (Stop).
        case answer
        /// A prompt reached the agent (UserPromptSubmit): typed, dictated, queued.
        case message
        /// The operator's comment in the Features tool window (`CommentDelivery`).
        case comment

        /// The trigger of a hook's event: Stop → answer, UserPromptSubmit → message.
        public init?(hookEvent: String?) {
            switch hookEvent {
            case "Stop": self = .answer
            case "UserPromptSubmit": self = .message
            default: return nil
            }
        }
    }

    public var project: UUID
    public var terminal: UUID
    /// The terminal's name as the operator sees it.
    public var agentName: String
    public var engine: AgentEngine
    public var override: HomeworkCheckOverride
    public var trigger: Trigger
    /// The checkout the agent works in (its cwd).
    public var cwd: String
    /// The project's docs folder when it is set up (`AgentDocsFolders`).
    public var docs: String?
    /// The text to check: the prompt, the comment, or Grok's last message at Stop.
    public var text: String?
    /// Claude Code at Stop: the turn is read from here (`HomeworkTurnText`).
    public var transcriptPath: String?
    /// The Claude config folders whose `projects/` may hold the transcript (the terminal's
    /// profile, the project's, `~/.claude`). A transcript anywhere else is not read.
    public var claudeConfigDirs: [String]

    public init(project: UUID, terminal: UUID, agentName: String, engine: AgentEngine,
                override: HomeworkCheckOverride, trigger: Trigger, cwd: String, docs: String?,
                text: String? = nil, transcriptPath: String? = nil, claudeConfigDirs: [String] = []) {
        self.project = project
        self.terminal = terminal
        self.agentName = agentName
        self.engine = engine
        self.override = override
        self.trigger = trigger
        self.cwd = cwd
        self.docs = docs
        self.text = text
        self.transcriptPath = transcriptPath
        self.claudeConfigDirs = claudeConfigDirs
    }

    /// The call for an agent terminal the app runs; nil for a plain shell, an adopted
    /// (external) session or a terminal whose check is Off (D3): those are never checked.
    @MainActor
    public init?(session: TerminalSession, store: TerminalStore, trigger: Trigger,
                 text: String? = nil, transcriptPath: String? = nil) {
        guard session.isClaudeTerminal, !session.isExternal, session.homeworkCheck != .off,
              let root = store.findRoot(session.projectID) else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var configs = [session.claudeConfigDir, store.claudeConfigDir(forProjectID: root.id)].compactMap { $0 }
        configs.append((home as NSString).appendingPathComponent(".claude"))
        self.init(project: root.id, terminal: session.id, agentName: session.displayTitle, engine: session.engine,
                  override: session.homeworkCheck, trigger: trigger,
                  cwd: session.cwd ?? session.worktreePath ?? root.cwd,
                  docs: AgentDocsFolders.path(projectID: root.id),
                  text: text, transcriptPath: transcriptPath, claudeConfigDirs: configs)
    }
}

extension TerminalStore {
    /// Sets a terminal's homework check (the tab menu's Automatic / Always On / Off) and saves.
    public func setHomeworkCheck(_ mode: HomeworkCheckOverride, for session: TerminalSession) {
        guard session.homeworkCheck != mode else { return }
        session.homeworkCheck = mode
        scheduleSave()
    }
}
