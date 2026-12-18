import Foundation
import OrchestratorShared

/// The `tracked_issue_*` commands (MCP tools of the same names): an agent's
/// list of the issues it identified, shown in the Issues tool window beside
/// its terminal. Every command takes `terminal` (UUID, sidebar title or
/// `name:<8hex>`; omitted: the caller) and answers with the whole list as it
/// now stands. Unknown arguments are refused, never dropped (the lesson of
/// `queue_prompt`).
extension ControlServer {
    static let trackedIssueFields: Set<String> = ["title", "detail", "location", "status"]

    @MainActor
    func trackedIssues(req: Request, projectID: UUID) throws -> AnyCodable? {
        try refuseUnknown(req, allowed: ["from", "terminal", "status"], command: "tracked_issues")
        let target = try trackedIssuesTarget(req: req, projectID: projectID)
        var filter: TrackedIssueStatus?
        if let raw = req.args?["status"]?.string, !raw.isEmpty {
            filter = try Self.status(raw)
        }
        return trackedIssuesReply(target, filter: filter)
    }

    @MainActor
    func trackedIssueAdd(req: Request, projectID: UUID) throws -> AnyCodable? {
        try refuseUnknown(req, allowed: Self.trackedIssueFields.union(["from", "terminal", "issues"]),
                          command: "tracked_issue_add")
        let target = try trackedIssuesTarget(req: req, projectID: projectID)
        var rows: [[String: Any]] = []
        if let list = req.args?["issues"]?.value as? [Any] {
            for (i, item) in list.enumerated() {
                guard let row = item as? [String: Any] else { throw CommandError("issues[\(i)] is not an object") }
                let unknown = row.keys.filter { !Self.trackedIssueFields.contains($0) }.sorted()
                if !unknown.isEmpty {
                    throw CommandError("issues[\(i)]: unknown field \(unknown.joined(separator: ", ")) (an issue takes title, detail, location, status)")
                }
                rows.append(row)
            }
        }
        if let title = req.args?["title"]?.string {
            var row: [String: Any] = ["title": title]
            for key in ["detail", "location", "status"] {
                if let v = req.args?[key]?.value { row[key] = v }
            }
            rows.insert(row, at: 0)
        }
        if rows.isEmpty { throw CommandError("title (or issues: [{title, …}]) required") }
        // Check every row before adding any, so a bad one adds nothing.
        let checked: [(title: String, detail: String?, location: String?, status: TrackedIssueStatus)] = try rows.enumerated().map { i, row in
            guard let title = TrackedIssueEdits.cleaned(row["title"] as? String) else {
                throw CommandError(rows.count == 1 ? "title is empty" : "issue \(i + 1) has no title")
            }
            let status = try (row["status"] as? String).map(Self.status) ?? .new
            return (title, row["detail"] as? String, row["location"] as? String, status)
        }
        let added = checked.compactMap {
            store.addTrackedIssue(to: target, title: $0.title, detail: $0.detail, location: $0.location, status: $0.status)
        }
        Log.info("tracked_issue_add: target=\(target.id.uuidString.prefix(8)) added=\(added.map(\.number))")
        var out = trackedIssuesDict(target, filter: nil)
        out["added"] = added.map(\.number)
        return AnyCodable(out)
    }

    @MainActor
    func trackedIssueUpdate(req: Request, projectID: UUID) throws -> AnyCodable? {
        try refuseUnknown(req, allowed: Self.trackedIssueFields.union(["from", "terminal", "number", "numbers", "note"]),
                          command: "tracked_issue_update")
        let target = try trackedIssuesTarget(req: req, projectID: projectID)
        let numbers = try Self.numbers(req)
        let change = TrackedIssueChange(
            title: req.args?["title"]?.string,
            detail: req.args?["detail"]?.string,
            location: req.args?["location"]?.string,
            note: req.args?["note"]?.string,
            status: try req.args?["status"]?.string.map(Self.status)
        )
        if change.isEmpty { throw CommandError("nothing to change: pass status, title, detail, location or note") }
        if numbers.count > 1, change.title != nil || change.detail != nil || change.location != nil {
            throw CommandError("several numbers take only status and note; change title, detail or location one issue at a time")
        }
        let missing = numbers.filter { n in !target.trackedIssues.contains { $0.number == n } }
        if !missing.isEmpty {
            throw CommandError("no issue \(missing.map { "#\($0)" }.joined(separator: ", ")) in \(target.displayTitle)")
        }
        for n in numbers { store.updateTrackedIssue(n, in: target, change) }
        return trackedIssuesReply(target, filter: nil)
    }

    @MainActor
    func trackedIssueRemove(req: Request, projectID: UUID) throws -> AnyCodable? {
        try refuseUnknown(req, allowed: ["from", "terminal", "number", "numbers"], command: "tracked_issue_remove")
        let target = try trackedIssuesTarget(req: req, projectID: projectID)
        let numbers = try Self.numbers(req)
        let missing = numbers.filter { n in !target.trackedIssues.contains { $0.number == n } }
        if !missing.isEmpty {
            throw CommandError("no issue \(missing.map { "#\($0)" }.joined(separator: ", ")) in \(target.displayTitle)")
        }
        for n in numbers { store.removeTrackedIssue(n, from: target) }
        return trackedIssuesReply(target, filter: nil)
    }

    // MARK: - Helpers

    private func refuseUnknown(_ req: Request, allowed: Set<String>, command: String) throws {
        let unknown = (req.args ?? [:]).keys.filter { !allowed.contains($0) }.sorted()
        if !unknown.isEmpty {
            let takes = allowed.subtracting(["from"]).sorted().joined(separator: ", ")
            throw CommandError("unknown argument \(unknown.joined(separator: ", ")): \(command) takes \(takes)")
        }
    }

    /// The agent terminal whose issues the call is about: `terminal`, else
    /// the caller.
    @MainActor
    private func trackedIssuesTarget(req: Request, projectID: UUID) throws -> TerminalSession {
        let fromSessionID = argUUID(req, "from")
        if let sid = fromSessionID, findInProject(sid, projectID: projectID) == nil {
            throw CommandError("sender not in current project")
        }
        let address = req.args?["terminal"]?.string?.trimmingCharacters(in: .whitespaces) ?? ""
        let targetID: UUID
        if address.isEmpty || UUID(uuidString: address) == fromSessionID {
            guard let sid = fromSessionID else { throw CommandError("terminal required (no caller session to default to)") }
            targetID = sid
        } else {
            let resolved = try resolveAddressStrict(address, projectID: projectID, callerSessionID: fromSessionID)
            guard let only = resolved.first else { throw CommandError("no terminal matches \(address)") }
            guard resolved.count == 1 else {
                throw CommandError("\(address) matches \(resolved.count) terminals — pass a UUID or name:<8hex> address")
            }
            targetID = only
        }
        guard let target = findInProject(targetID, projectID: projectID) else {
            throw CommandError("\(address) is not a terminal in this project")
        }
        guard target.isClaudeTerminal else {
            throw CommandError("\(target.displayTitle) is a plain shell, not an agent terminal")
        }
        return target
    }

    private static func status(_ raw: String) throws -> TrackedIssueStatus {
        // "in progress", "in-progress" and "inProgress" read as in_progress too.
        let key = raw.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_")
        let normalized = key == "inprogress" ? "in_progress" : key
        guard let s = TrackedIssueStatus(rawValue: normalized) else {
            throw CommandError("status must be new, discussed, in_progress or done (got \(raw))")
        }
        return s
    }

    /// `number` and / or `numbers`, as ints or "#3" / "3" strings.
    private static func numbers(_ req: Request) throws -> [Int] {
        func parse(_ v: Any) -> Int? {
            if let i = v as? Int { return i }
            if let d = v as? Double, d == d.rounded() { return Int(d) }
            if let s = v as? String { return Int(s.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) }
            return nil
        }
        var out: [Int] = []
        if let v = req.args?["number"]?.value {
            guard let n = parse(v) else { throw CommandError("number must be an issue number like 3") }
            out.append(n)
        }
        if let list = req.args?["numbers"]?.value as? [Any] {
            for v in list {
                guard let n = parse(v) else { throw CommandError("numbers must be issue numbers like [1, 2]") }
                out.append(n)
            }
        }
        if out.isEmpty { throw CommandError("number (or numbers) required") }
        var seen = Set<Int>()
        return out.filter { seen.insert($0).inserted }
    }

    @MainActor
    private func trackedIssuesDict(_ target: TerminalSession, filter: TrackedIssueStatus?) -> [String: Any] {
        let issues = target.trackedIssues.filter { filter == nil || $0.status == filter }
        var counts: [String: Int] = [:]
        for s in TrackedIssueStatus.allCases {
            counts[s.rawValue] = target.trackedIssues.filter { $0.status == s }.count
        }
        return [
            "terminal": Self.managerAddress(title: target.displayTitle, sessionID: target.id),
            "issues": issues.map(\.reply),
            "counts": counts,
        ]
    }

    @MainActor
    private func trackedIssuesReply(_ target: TerminalSession, filter: TrackedIssueStatus?) -> AnyCodable {
        AnyCodable(trackedIssuesDict(target, filter: filter))
    }
}
