import AppKit
import Foundation
import OrchestratorCore
import OrchestratorProjectDocs

/// Feeds knowledge base analytics and the homework check's read lists from the running app:
/// every finished tool call of an agent terminal (`ControlServer.toolUseObserver`) and every
/// agent launch that carried the knowledge index (`AgentDocsFolders.onLaunch`).
///
/// `toolUsed` runs on main once per tool call of every agent, so it does two dictionary
/// reads (the terminal, for its name; the project's cached docs folder) and two enqueues
/// (`KnowledgeUsageRecorder.toolUsed`, `HomeworkReads.toolUsed`). No file-system call, no
/// `@Published` change, no Bash parsing; that all happens on the two queues.
@MainActor
final class KnowledgeUsageObserver {
    private struct Known { weak var session: TerminalSession? }

    /// Nil when `kb-analytics.sqlite` cannot be opened; the read lists are still kept.
    let usage: KnowledgeUsageRecorder?
    let reads: HomeworkReads?
    /// The terminal with this id; a walk of the project tree, asked once per terminal.
    private let findSession: @MainActor (UUID) -> TerminalSession?
    private var sessions: [UUID: Known] = [:]

    init(usage: KnowledgeUsageRecorder?, reads: HomeworkReads? = nil,
         findSession: @escaping @MainActor (UUID) -> TerminalSession?) {
        self.usage = usage
        self.reads = reads
        self.findSession = findSession
    }

    /// One PostToolUse event of `session`.
    func toolUsed(project: UUID, session: UUID, event: AgentStateEvent) {
        PerfTrace.measure("kb.usage.observe", warnMs: 1) {
            guard let tool = event.toolName else { return }
            let docs = AgentDocsFolders.path(projectID: project).map { URL(fileURLWithPath: $0, isDirectory: true) }
            let use = AgentToolUse(project: project, session: session, toolName: tool, filePath: event.filePath,
                                   pattern: event.pattern, command: event.command, cwd: event.cwd)
            reads?.toolUsed(use, docs: docs)
            usage?.toolUsed(use, agent: name(of: session), docs: docs)
        }
    }

    /// An agent launch, after its command was built. Stores one `index` event when the
    /// launch's docs block carried an index that lists documents. The text is the one the
    /// block read (`AgentDocsPrompt.carriedIndex`); its documents are counted off main.
    func launched(_ launch: AgentDocsFolders.Launch) {
        guard let usage, let session = launch.session, let folder = launch.folder,
              let index = AgentDocsPrompt.carriedIndex(docsFolder: folder) else { return }
        let (project, agent) = (launch.project, name(of: session))
        DispatchQueue.global(qos: .utility).async {
            let listed = AgentDocsPrompt.documentCount(index: index)
            guard listed > 0 else { return }
            usage.record(KnowledgeUsageEvent(project: project, session: session, agent: agent,
                                             kind: .index, source: .launch, hitCount: listed))
        }
    }

    /// Stores what is pending before the app quits, waiting at most `timeout`: the recorder
    /// and the read lists keep up to 5 seconds in memory. The waits are on their own queues,
    /// which never need main. The read lists go first: a list cleared in their batch hands
    /// its nudges' answers to the recorder.
    nonisolated static func flushBeforeQuit(_ usage: KnowledgeUsageRecorder?, reads: HomeworkReads? = nil,
                                            timeout: TimeInterval = 2) {
        let stored = DispatchSemaphore(value: 0)
        Task.detached {
            await reads?.flush()
            await usage?.flush()
            stored.signal()
        }
        _ = stored.wait(timeout: .now() + timeout)
    }

    /// The terminal's name as the operator sees it now; "" when it is gone.
    private func name(of id: UUID) -> String {
        if let session = sessions[id]?.session { return session.displayTitle }
        guard let session = findSession(id) else {
            sessions[id] = nil
            return ""
        }
        if sessions.count >= 512 { sessions = sessions.filter { $0.value.session != nil } }
        sessions[id] = Known(session: session)
        return session.displayTitle
    }
}
