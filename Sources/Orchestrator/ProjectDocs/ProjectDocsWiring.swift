import AppKit
import Foundation
import OrchestratorCore
import OrchestratorProjectDocs

/// Connects Project docs to the rest of the app: the `docs_*` control-socket
/// commands, the cached docs state an agent launch reads, and the delivery of
/// the operator's comments to a feature's owner agent.
@MainActor
enum ProjectDocsWiring {
    private static weak var control: ControlServer?
    private static weak var terminals: TerminalStore?

    /// The app's one store (`OrchestratorApp` injects it as the `@EnvironmentObject`).
    static let store = ProjectDocsStore()
    /// The app's one Project tree store (the Project tree tool window), injected beside it.
    static let treeStore = ProjectTreeStore()
    /// The app's one recorder of knowledge base use (`<App Support>/kb-analytics.sqlite`);
    /// nil when the database cannot be opened, and then nothing is recorded.
    static let usage: KnowledgeUsageRecorder? =
        (try? KnowledgeUsageDatabase(url: KnowledgeUsageDatabase.defaultURL())).map(KnowledgeUsageRecorder.init(database:))
    /// The app's one set of homework read lists (`<App Support>/homework/`): what each agent
    /// terminal read in its conversation (feature `homework-check`, D4 / D5). A list cleared
    /// with nudges in it stores their answers in `usage` first.
    static let reads = HomeworkReads(directory: HomeworkReads.defaultDirectory(), usage: usage)
    /// The app's one homework check (`homework_check`, comments in the Features tool window); nudges are logged
    /// in `kb-analytics.sqlite` beside the usage events.
    static let homework = HomeworkChecker(reads: reads, usage: usage)
    /// Which terminal owns a feature in which phase, for the homework check's tab symbol and menu.
    static let homeworkTabs = HomeworkTabStates(docs: store)
    private static var usageObserver: KnowledgeUsageObserver?

    static func makeHandlers(terminals: TerminalStore, server: ControlServer) -> DatabaseCommandHandlers {
        control = server
        self.terminals = terminals
        // An agent launch reads the cached docs folder, which the store writes whenever it
        // learns a state. A docs tool window refreshes a project when it is shown; a project whose
        // docs tool windows were never opened is refreshed here: every project now, and a project after
        // each launch in it. That also starts its auto-commit, so an agent's edits are
        // committed without a docs tool window ever being opened.
        // The same hop to main runs after the launch built its command, so the index the
        // launch carried is there to be recorded (`KnowledgeUsageObserver.launched`).
        AgentDocsFolders.onLaunch { [weak terminals] launch in
            Task { @MainActor in
                usageObserver?.launched(launch)
                guard let root = terminals?.findRoot(launch.project) else { return }
                store.refresh(DocsProject(root))
            }
        }
        let observer = KnowledgeUsageObserver(usage: usage, reads: reads) { [weak terminals] id in terminals?.findSession(id) }
        usageObserver = observer
        server.toolUseObserver = { project, session, event in
            observer.toolUsed(project: project, session: session, event: event)
        }
        // A conversation that starts over (startup, /clear) starts its read list over; a
        // closed terminal takes its list with it.
        server.agentSessionObserver = { project, terminal, source in
            reads.started(project: project, terminal: terminal, source: source)
        }
        terminals.onSessionRemoved = { session in
            reads.removed(project: session.projectID, terminal: session.id)
        }
        // A fork carries its source's conversation, so it has read what the source read.
        terminals.onSessionForked = { source, fork in
            reads.forked(project: source.projectID, source: source.id, fork: fork.id)
        }
        server.homeworkChecker = { call in await homework.check(call) }
        // Up to 5 seconds of events and reads are in memory: store them before the app goes.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            KnowledgeUsageObserver.flushBeforeQuit(usage, reads: reads)
        }
        for root in terminals.roots { store.refresh(DocsProject(root)) }
        return ProjectDocsControlHandlers.make(hooks: ProjectDocsHandlerHooks(
            mainCheckout: { [weak terminals] id in terminals?.findRoot(id)?.cwd },
            sessionExists: { [weak terminals] project, session in terminals?.findSession(session)?.projectID == project },
            callerName: { [weak terminals] id in terminals?.findSession(id)?.displayTitle }
        ), usage: usage, reads: reads)
    }

    /// Sends the operator's comments to a feature's owner. The UI calls
    /// `commentDelivery.deliver(comment:feature:project:)` after adding a
    /// comment or a reply.
    static let commentDelivery = CommentDelivery(send: { project, session, text in
        control?.deliverFromApp(projectID: project, to: session, fromLabel: CommentDelivery.fromLabel,
                                type: "task", content: text) != nil
    }, homework: { project, owner, text in
        // The owner's terminal, looked up on main; the check runs off it.
        let call = await MainActor.run { () -> HomeworkCheckCall? in
            guard let store = terminals, let session = store.findSession(owner), session.projectID == project else { return nil }
            return HomeworkCheckCall(session: session, store: store, trigger: .comment, text: text)
        }
        guard let call else { return nil }
        return await homework.check(call)
    })
}
