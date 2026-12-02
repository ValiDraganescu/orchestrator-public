import Foundation
import OrchestratorShared

/// Channel delivery by typing. Claude gets channel messages pushed live
/// (`notifications/claude/channel`). Two kinds of agent can't take a push,
/// so their messages are queued here and TYPED into the prompt as
/// `<channel …>` blocks (bracketed paste + Enter):
/// - Grok Build, which has no push channel (every message, `ControlServer.record`);
/// - a Claude whose live process runs without the orchestrator channel
///   (Claude Code re-hosted it in its background daemon, which drops the
///   `--dangerously-load-development-channels` flag; `ControlServer.deliver`).
///
/// It types when the agent can take input:
/// - its prompt is up (Grok: `agentPromptReady`; Claude: its `orc mcp`
///   subscribed, which is why it is here at all),
/// - it is not mid-turn (`activity` not `.working` / `.background`),
/// - the user hasn't typed into that terminal in the last few seconds.
/// Otherwise a 1.5s retry keeps trying; a Stop hook (activity change) or a
/// SessionStart flushes at once. Messages stay in the Broker as usual, so
/// `get_messages` still works.
@MainActor
public final class TypedInbox {
    private weak var store: TerminalStore?
    private var queues: [UUID: [String]] = [:]
    private var retry: Timer?
    /// Typing within this window means the user is at that prompt.
    static let userTypingGrace: TimeInterval = 4

    init(store: TerminalStore) {
        self.store = store
    }

    public func enqueue(_ message: ChannelMessage, to session: TerminalSession) {
        let block = GrokTerminal.channelBlock(from: message.from, type: message.type, id: message.id,
                                              replyTo: message.replyTo, content: message.content)
        queues[session.id, default: []].append(block)
        session.queuedMessageCount = queues[session.id]?.count ?? 0
        flush(session)
    }

    /// Type everything queued for `session` now, if it can take input.
    public func flush(_ session: TerminalSession) {
        guard let pending = queues[session.id], !pending.isEmpty else { return }
        guard let view = session.view, Self.canType(session: session, view: view) else {
            scheduleRetry()
            return
        }
        queues[session.id] = nil
        session.queuedMessageCount = 0
        view.feedInput(pending.joined(separator: "\n\n"), submit: true)
        // Busy until the hooks say otherwise — a second flush racing the
        // UserPromptSubmit hook must not type into the running turn.
        session.activity = .working
    }

    /// Drop a closed terminal's queue.
    public func forget(_ sessionID: UUID) {
        queues[sessionID] = nil
    }

    static func canType(session: TerminalSession, view: TerminalHostView,
                        now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard session.isRunning, session.engine == .claude || session.agentPromptReady,
              session.claudeReadyHandler == nil else { return false }
        switch session.activity {
        case .working, .background: return false
        case .none, .finished, .needsInput: break
        }
        if let last = view.lastUserKeystrokeAt, now - last < userTypingGrace { return false }
        return true
    }

    private func scheduleRetry() {
        guard retry == nil else { return }
        retry = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.retryTick() }
        }
    }

    private func retryTick() {
        guard let store else { return }
        for id in Array(queues.keys) {
            guard let session = store.findSession(id), session.isRunning else {
                queues[id] = nil
                continue
            }
            flush(session)
        }
        if queues.values.allSatisfy(\.isEmpty) {
            retry?.invalidate()
            retry = nil
        }
    }
}
