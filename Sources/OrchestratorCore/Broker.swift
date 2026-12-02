import Foundation
import OrchestratorShared

/// In-memory channel message ring buffer plus derived UI state (unread
/// counts, running-agent presence) exposed as `@Published` properties so
/// SwiftUI views can observe directly.
///
/// Partitioned by `(projectID, sessionID)` per PRD FR-8: a connection on
/// project A cannot subscribe to a session that belongs to project B, and
/// we enforce that invariant here at storage time — cross-project reads
/// return empty, cross-project `record` is a no-op. All routing decisions
/// (including the "session X belongs to project P" lookup) live in
/// `ControlServer`, which calls the project-aware variants of these APIs.
///
/// Non-partitioned (legacy-shape) APIs — `recent(for:limit:)`,
/// `transcript(for:)`, `markRead(for:)`, `unreadCount(for:)` — still exist
/// for UI callers (sidebar, detail view) that already know which session
/// they're looking at. They look across all projects because the UI layer
/// has already resolved the session through `TerminalStore`, which itself
/// enumerates only the sessions the user can see.
@MainActor
public final class Broker: ObservableObject {
    public init() {}

    /// Inbox: messages where the session appears in `toSessionIDs`. Keyed
    /// by (projectID → sessionID → [messages]).
    @Published private var messages: [UUID: [UUID: [ChannelMessage]]] = [:]
    /// Outbound: messages where the session is `fromSessionID`. Same keying
    /// as `messages`.
    @Published private var outbound: [UUID: [UUID: [ChannelMessage]]] = [:]
    /// Index into `messages[projectID][sessionID]` below which everything is
    /// "read". Starts at 0; set to messages.count by `markRead`.
    @Published private var lastReadIndex: [UUID: [UUID: Int]] = [:]
    /// Sessions currently subscribed to their own inbox — i.e. live Claude
    /// agents. Updated by `ControlServer` whenever subscriptions change.
    @Published public var runningAgentIDs: Set<UUID> = []

    private let maxBufferPerSession = 50

    // MARK: - Project-scoped API (used by ControlServer)

    /// Record a message against every recipient in `message.toSessionIDs`
    /// that belongs to `projectID`. Also records against the sender's
    /// outbound buffer in the same project. Cross-project recipients are
    /// ignored — they should never reach this call because ControlServer
    /// scopes recipients before handing them to us.
    public func record(projectID: UUID, message: ChannelMessage) {
        var perSession = messages[projectID] ?? [:]
        var readIdx = lastReadIndex[projectID] ?? [:]
        for sessionID in message.toSessionIDs {
            var list = perSession[sessionID] ?? []
            list.append(message)
            if list.count > maxBufferPerSession {
                let trimmed = list.count - maxBufferPerSession
                list.removeFirst(trimmed)
                if let idx = readIdx[sessionID] {
                    readIdx[sessionID] = max(0, idx - trimmed)
                }
            }
            perSession[sessionID] = list
        }
        messages[projectID] = perSession
        lastReadIndex[projectID] = readIdx

        if let sender = message.fromSessionID {
            var outPerSession = outbound[projectID] ?? [:]
            var list = outPerSession[sender] ?? []
            list.append(message)
            if list.count > maxBufferPerSession {
                list.removeFirst(list.count - maxBufferPerSession)
            }
            outPerSession[sender] = list
            outbound[projectID] = outPerSession
        }
    }

    public func recent(projectID: UUID, sessionID: UUID, limit: Int) -> [ChannelMessage] {
        let all = messages[projectID]?[sessionID] ?? []
        return Array(all.suffix(max(0, limit)))
    }

    /// Flat snapshot of every inbound message recorded against any
    /// session in `projectID`. Used by `TaskAgentBindingTracker` to
    /// walk recent traffic and update its per-terminal binding state.
    /// Walks the inbox dictionary only — outbound is reachable via the
    /// recipients' inbox entry already (every send is recorded against
    /// each recipient), so no de-dup is needed beyond the broker's own
    /// internal ring-buffer guarantees.
    ///
    /// Result is unordered with respect to timestamp; callers that
    /// need a chronological view sort on `timestamp` themselves.
    public func allMessages(projectID: UUID) -> [ChannelMessage] {
        guard let perSession = messages[projectID] else { return [] }
        var out: [ChannelMessage] = []
        for list in perSession.values { out.append(contentsOf: list) }
        return out
    }

    /// Cross-project flat snapshot of every inbound message. Used by
    /// `TaskAgentBindingTracker` in V2 — the tracker is wired at app
    /// boot before any specific project is focused, so it observes
    /// the whole broker rather than re-binding on project switch.
    /// Task filenames carry their PRD's number; the chance of two
    /// different projects holding the same `TASK_3-AFK-foo.md` and
    /// it actually being the same active payload is acceptable as a
    /// v1 simplification.
    public func allMessages() -> [ChannelMessage] {
        var out: [ChannelMessage] = []
        for perSession in messages.values {
            for list in perSession.values { out.append(contentsOf: list) }
        }
        return out
    }

    public func markRead(projectID: UUID, sessionID: UUID) {
        let total = messages[projectID]?[sessionID]?.count ?? 0
        var readIdx = lastReadIndex[projectID] ?? [:]
        let prev = readIdx[sessionID] ?? 0
        guard prev != total else { return }
        readIdx[sessionID] = total
        lastReadIndex[projectID] = readIdx
    }

    // MARK: - Unpartitioned UI convenience (looks across all projects)

    /// Cross-project lookup for a session's recent inbox. Used by UI paths
    /// that already have a session id in hand (not a project context).
    public func recent(for sessionID: UUID, limit: Int) -> [ChannelMessage] {
        for (_, perSession) in messages {
            if let list = perSession[sessionID] {
                return Array(list.suffix(max(0, limit)))
            }
        }
        return []
    }

    /// Cross-project unread count for UI. See note on `recent(for:limit:)`.
    public func unreadCount(for sessionID: UUID) -> Int {
        var total = 0
        var read = 0
        for (_, perSession) in messages where perSession[sessionID] != nil {
            total = perSession[sessionID]?.count ?? 0
        }
        for (_, idx) in lastReadIndex where idx[sessionID] != nil {
            read = idx[sessionID] ?? 0
        }
        return max(0, total - read)
    }

    /// Reset the unread cursor for a session without requiring a project id
    /// at the callsite. Called from sidebar selection handlers.
    public func markRead(for sessionID: UUID) {
        for (projectID, perSession) in messages where perSession[sessionID] != nil {
            markRead(projectID: projectID, sessionID: sessionID)
            return
        }
    }

    /// Merged transcript for the per-terminal channel log pane: inbox +
    /// outbound for this session, sorted by timestamp ascending. De-dup by
    /// message id in case a session ever sends to itself.
    public func transcript(for sessionID: UUID) -> [ChannelMessage] {
        var inbox: [ChannelMessage] = []
        var sent: [ChannelMessage] = []
        for (_, perSession) in messages {
            if let list = perSession[sessionID] { inbox = list; break }
        }
        for (_, perSession) in outbound {
            if let list = perSession[sessionID] { sent = list; break }
        }
        var seen = Set<String>()
        var merged: [ChannelMessage] = []
        merged.reserveCapacity(inbox.count + sent.count)
        for m in inbox + sent where seen.insert(m.id).inserted {
            merged.append(m)
        }
        merged.sort { $0.timestamp < $1.timestamp }
        return merged
    }

    /// Replace the presence set. Called by `ControlServer` on subscribe +
    /// cleanup. No-op if the set hasn't changed.
    public func setRunningAgents(_ ids: Set<UUID>) {
        guard ids != runningAgentIDs else { return }
        runningAgentIDs = ids
    }
}
