import Foundation

/// A field of an issue to change. `nil` leaves it as it is; an empty
/// string clears an optional field.
public struct TrackedIssueChange: Sendable {
    public var title: String?
    public var detail: String?
    public var location: String?
    public var note: String?
    public var status: TrackedIssueStatus?

    public init(title: String? = nil, detail: String? = nil, location: String? = nil,
                note: String? = nil, status: TrackedIssueStatus? = nil) {
        self.title = title
        self.detail = detail
        self.location = location
        self.note = note
        self.status = status
    }

    public var isEmpty: Bool {
        title == nil && detail == nil && location == nil && note == nil && status == nil
    }
}

/// Editing a terminal's tracked issues: the `tracked_issue_*` commands and
/// the Issues tool window both go through here, so every change is saved.
@MainActor
public extension TerminalStore {
    /// Adds an issue; nil when the title is empty.
    @discardableResult
    func addTrackedIssue(to session: TerminalSession, title: String, detail: String? = nil,
                         location: String? = nil, status: TrackedIssueStatus = .new) -> TrackedIssue? {
        guard let title = TrackedIssueEdits.cleaned(title) else { return nil }
        let number = TrackedIssueEdits.nextNumber(session.trackedIssues, highWater: session.trackedIssueHighWater)
        let issue = TrackedIssue(number: number, title: title,
                                 detail: TrackedIssueEdits.cleaned(detail),
                                 location: TrackedIssueEdits.cleaned(location),
                                 status: status)
        session.trackedIssues.append(issue)
        session.trackedIssueHighWater = number
        scheduleSave()
        return issue
    }

    /// Applies `change` to issue `number`; the updated issue, or nil when
    /// the terminal has no such issue.
    @discardableResult
    func updateTrackedIssue(_ number: Int, in session: TerminalSession, _ change: TrackedIssueChange) -> TrackedIssue? {
        guard let i = session.trackedIssues.firstIndex(where: { $0.number == number }) else { return nil }
        var issue = session.trackedIssues[i]
        if let title = change.title.flatMap(TrackedIssueEdits.cleaned) { issue.title = title }
        if let detail = change.detail { issue.detail = TrackedIssueEdits.cleaned(detail) }
        if let location = change.location { issue.location = TrackedIssueEdits.cleaned(location) }
        if let note = change.note { issue.note = TrackedIssueEdits.cleaned(note) }
        if let status = change.status { issue.status = status }
        guard issue != session.trackedIssues[i] else { return issue }
        issue.updatedAt = Date()
        session.trackedIssues[i] = issue
        scheduleSave()
        return issue
    }

    /// Removes issue `number`; false when there is none.
    @discardableResult
    func removeTrackedIssue(_ number: Int, from session: TerminalSession) -> Bool {
        let before = session.trackedIssues.count
        session.trackedIssues.removeAll { $0.number == number }
        guard session.trackedIssues.count != before else { return false }
        scheduleSave()
        return true
    }

    /// Removes every issue marked done; how many went.
    @discardableResult
    func clearDoneTrackedIssues(in session: TerminalSession) -> Int {
        let before = session.trackedIssues.count
        session.trackedIssues.removeAll { $0.status == .done }
        let removed = before - session.trackedIssues.count
        if removed > 0 { scheduleSave() }
        return removed
    }
}
