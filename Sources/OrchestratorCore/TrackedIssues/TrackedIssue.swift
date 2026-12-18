import Foundation

/// Where a tracked issue stands. The agent moves it along as the work goes;
/// the operator can change it from the panel too.
public enum TrackedIssueStatus: String, Codable, CaseIterable, Sendable {
    /// Found, not talked about yet.
    case new
    /// Talked through with the operator (what to do about it is agreed, or
    /// it was set aside), not done yet.
    case discussed
    /// Being worked on now (raw value `in_progress`).
    case inProgress = "in_progress"
    /// Fixed, answered or otherwise closed.
    case done

    public var label: String {
        switch self {
        case .new: return "New"
        case .discussed: return "Discussed"
        case .inProgress: return "In progress"
        case .done: return "Done"
        }
    }
}

/// One issue an agent identified and tracks for its operator, kept on the
/// agent's terminal (`TerminalSession.trackedIssues`, persisted as
/// `PersistedSessionV5.trackedIssues`). Not the project docs' Issues tracker
/// (`project-docs/issues/`): these belong to one conversation.
public struct TrackedIssue: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// `#n` in the panel and in the tools: what the agent and the operator
    /// call it. Unique in its terminal, never reused there.
    public var number: Int
    public var title: String
    /// What is wrong, in a few sentences.
    public var detail: String?
    /// Where it is (`path/to/file.swift:42`, a screen, an endpoint).
    public var location: String?
    /// What was decided, or how it was fixed.
    public var note: String?
    public var status: TrackedIssueStatus
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), number: Int, title: String, detail: String? = nil,
                location: String? = nil, note: String? = nil, status: TrackedIssueStatus = .new,
                createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id
        self.number = number
        self.title = title
        self.detail = detail
        self.location = location
        self.note = note
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// A tolerant decoder: an unknown status reads as `new`, so a later
    /// build's value never drops the user's issues.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        number = try c.decode(Int.self, forKey: .number)
        title = try c.decode(String.self, forKey: .title)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        location = try c.decodeIfPresent(String.self, forKey: .location)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        let raw = try c.decodeIfPresent(String.self, forKey: .status) ?? "new"
        status = TrackedIssueStatus(rawValue: raw) ?? .new
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    /// The row a tool answers with.
    public var reply: [String: Any] {
        var out: [String: Any] = ["number": number, "title": title, "status": status.rawValue]
        if let detail { out["detail"] = detail }
        if let location { out["location"] = location }
        if let note { out["note"] = note }
        return out
    }
}

/// The edits the tools and the panel make, pure so they read the same from
/// both. Text is trimmed; an empty optional field clears it.
public enum TrackedIssueEdits {
    /// The number the next issue gets: one past the highest ever given in
    /// this terminal (`highWater`), so a removed issue's number is never
    /// handed out again.
    public static func nextNumber(_ issues: [TrackedIssue], highWater: Int) -> Int {
        max(issues.map(\.number).max() ?? 0, highWater) + 1
    }

    /// nil for an empty string, so "" clears a field.
    public static func cleaned(_ text: String?) -> String? {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
