import Foundation

/// Sends the operator's comment (or their reply under one) as ONE channel `task`: to the agent
/// terminal shown beside the page when there is one (`to`), else to the agent that owns the
/// feature.
///
/// No terminal beside the page and no owner, or an owner whose session is gone: nothing is sent. The comment
/// stays open in `comments.json`, so `docs_comments` shows it and
/// `docs_feature_claim` returns it to whoever claims the feature next.
///
/// The UI calls `deliver` on the main actor right after `CommentStore.add` /
/// `reply`. The app builds one with `send` = `ControlServer.deliverFromApp`
/// (`ProjectDocsWiring`).
public struct CommentDelivery {
    public enum Outcome: Equatable, Sendable {
        /// The task went to this session.
        case sent(UUID)
        /// Nobody claimed the feature.
        case noOwner
        /// The owner's session is closed; the ownership was cleared.
        case ownerGone(UUID)
    }

    /// The label the task comes from in the agent's channel.
    public static let fromLabel = "operator"

    public let owners: FeatureOwners
    /// (project, session, text) → whether the session exists in the project
    /// and the message went out.
    public let send: @MainActor (UUID, UUID, String) -> Bool
    /// The homework check on the comment for its owner (D11 of `features/homework-check/`):
    /// (project, owner, the comment's words) → the note to append, nil for none. Runs off main.
    public let homework: (@Sendable (UUID, UUID, String) async -> String?)?

    public init(owners: FeatureOwners = FeatureOwners(), send: @escaping @MainActor (UUID, UUID, String) -> Bool,
                homework: (@Sendable (UUID, UUID, String) async -> String?)? = nil) {
        self.owners = owners
        self.send = send
        self.homework = homework
    }

    /// Sends the task, with the homework check's note under it when the owner is checked and
    /// the comment talks about something it has not read. The same note for Claude and Grok:
    /// the app writes the text, and a Grok agent gets it typed (`TypedInbox`).
    @MainActor
    @discardableResult
    public func deliver(comment: DocComment, feature: String, project: UUID, to target: UUID? = nil) async -> Outcome {
        if let target, await send(comment: comment, feature: feature, project: project, to: target) {
            return .sent(target)
        }
        guard let owner = owners.owner(feature: feature, project: project) else { return .noOwner }
        var message = Self.message(comment: comment, feature: feature)
        if let homework, let note = await homework(project, owner, Self.checkedText(comment: comment)) {
            message += "\n\n" + note
        }
        guard send(project, owner, message) else {
            owners.clear(feature: feature, project: project)
            return .ownerGone(owner)
        }
        return .sent(owner)
    }

    /// The task to one session, with its homework note; false when the session is gone.
    @MainActor
    private func send(comment: DocComment, feature: String, project: UUID, to session: UUID) async -> Bool {
        var message = Self.message(comment: comment, feature: feature)
        if let homework, let note = await homework(project, session, Self.checkedText(comment: comment)) {
            message += "\n\n" + note
        }
        return send(project, session, message)
    }

    /// What the homework check reads: the operator's own words (the comment, or their latest
    /// reply under it), not the task's fixed wording nor the page text the comment quotes.
    static func checkedText(comment: DocComment) -> String {
        if let reply = comment.replies.last, reply.isFromOperator { return reply.body }
        return comment.body
    }

    /// The task's text: what was said, where it points, and how to answer.
    public static func message(comment: DocComment, feature: String) -> String {
        let lastReply = comment.replies.last
        let isReply = lastReply?.isFromOperator == true
        var lines = [
            isReply
                ? "The operator replied under comment \(comment.id) on feature `\(feature)` (the Features tool window)."
                : "The operator commented on feature `\(feature)` (the Features tool window).",
            "",
            "Comment id: \(comment.id)",
            "Points at: \(comment.anchor.summary)",
        ]
        let anchor = comment.anchor
        for (name, value) in [("Tab", anchor.tab), ("Screen", anchor.screen), ("Heading", anchor.heading), ("Quoted text", anchor.text)] {
            if let value, !value.isEmpty, value != anchor.summary { lines.append("\(name): \(value)") }
        }
        lines += ["", isReply ? "The comment:" : "Comment:", comment.body]
        if isReply, let lastReply {
            lines += ["", "Their reply:", lastReply.body]
        }
        lines += [
            "",
            "Do what it asks in the feature's docs (and the code, when it means the code), then answer with "
                + "`docs_comment_reply { feature: \"\(feature)\", id: \"\(comment.id)\", text, resolve }`: "
                + "say what you changed, or what you need to know; `resolve: true` when it is settled. "
                + "`docs_comments { feature: \"\(feature)\" }` shows the whole thread.",
        ]
        return lines.joined(separator: "\n")
    }
}
