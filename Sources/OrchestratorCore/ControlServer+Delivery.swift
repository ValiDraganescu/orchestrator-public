import Foundation
import OrchestratorShared

/// One `subscribe`d connection: an `orc mcp` serving one Claude process.
struct ChannelSubscriber {
    /// Subscribe order. The newest subscriber of a session is its live
    /// Claude: a second `orc mcp` for the same terminal means the session
    /// moved to another Claude process (Claude Code re-hosting it in its
    /// background daemon, an MCP reconnect), and the older process no
    /// longer runs the conversation.
    let seq: Int
    /// Its Claude was launched with the orchestrator channel enabled
    /// (`--dangerously-load-development-channels server:orchestrator`),
    /// so a push reaches the model. Claude Code drops pushes otherwise,
    /// silently.
    let channels: Bool
}

extension ControlServer {
    /// Hand `message` to each recipient: pushed to every subscriber, and
    /// counted as pushed only when the session's live subscriber listens
    /// for channel pushes. A running Claude whose live subscriber can't
    /// (re-hosted without the channel flag) gets the message typed into
    /// its prompt instead (`TypedInbox`), so a worker's `result` still
    /// wakes its manager. A recipient with no subscriber yet (booting)
    /// keeps it in the Broker for the flush on `subscribe`.
    @MainActor
    @discardableResult
    func deliver(_ message: ChannelMessage, projectID: UUID) -> (pushed: Int, typed: Int) {
        var pushed = 0
        var typed = 0
        let projectSubs = subscriptions[projectID] ?? [:]
        for sessionID in message.toSessionIDs {
            let keys = (projectSubs[sessionID] ?? []).filter { connections[$0] != nil }
            for key in keys {
                if let conn = connections[key] { pushEvent(to: conn, message: message) }
            }
            guard let live = Self.liveSubscriber(keys.compactMap { subscribers[$0] }) else { continue }
            if live.channels {
                pushed += 1
            } else if let session = findInProject(sessionID, projectID: projectID),
                      session.engine == .claude, session.isClaudeTerminal, !session.isExternal {
                if session.queuedMessageCount == 0 {
                    Log.info("ControlServer: \(session.displayTitle) runs without the orchestrator channel (re-hosted Claude?) — typing channel messages into its prompt")
                }
                store.typedInbox.enqueue(message, to: session)
                typed += 1
            }
        }
        return (pushed, typed)
    }

    /// The newest subscriber: the process that runs the conversation now.
    static func liveSubscriber(_ subs: [ChannelSubscriber]) -> ChannelSubscriber? {
        subs.max { $0.seq < $1.seq }
    }
}
