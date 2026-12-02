import Foundation
import OrchestratorCore

// OWNER: dbx-agent. Write approvals, the Inbox and saved query files. The
// signatures are the contract the UI and the control handlers code
// against.
extension DatabaseExplorerStore {
    // MARK: Loading

    func loadInbox(projectID: UUID) {
        inbox[projectID] = (try? repository?.inbox(projectID: projectID)) ?? []
    }

    func loadApprovals(projectID: UUID) {
        pendingApprovals[projectID] = (try? repository?.approvals(projectID: projectID, pendingOnly: true)) ?? []
    }

    /// Re-reads `.orchestrator/queries/` from disk (the files are the
    /// truth: they travel with the repo and are edited by hand too).
    public func reloadSavedQueries(projectID: UUID) {
        guard let root = projectRoot(projectID) else {
            savedQueries[projectID] = []
            return
        }
        savedQueries[projectID] = SavedQueryPaths.load(projectRoot: root)
    }

    // MARK: Write approvals

    /// Files a write for approval (dry-run included), publishes it in
    /// `pendingApprovals`, and suspends until the operator decides (or
    /// `timeout` passes → `.expired`). Approved → it runs (in one
    /// transaction) and the returned approval carries the outcome.
    /// `origin` nil = the operator's own console write.
    public func requestApproval(connectionID: UUID, sql: String, reason: String?, origin: AgentOrigin?,
                                timeout: TimeInterval = 900) async -> WriteApproval {
        guard let conn = connection(connectionID) else {
            return WriteApproval(projectID: UUID(), connectionID: connectionID, origin: origin, reason: reason, sql: sql,
                                 status: .failed, outcome: "Unknown connection.")
        }
        var approval = WriteApproval(projectID: conn.projectID, connectionID: connectionID, origin: origin, reason: reason, sql: sql)
        do {
            approval.dryRun = try await dryRun(sql, on: connectionID)
        } catch {
            // Could not even reach the server: nothing to show the operator.
            approval.status = .failed
            approval.outcome = "Dry run could not run: \(error.localizedDescription)"
            approval.decidedAt = Date()
            try? repository?.upsert(approval)
            return approval
        }
        try? repository?.upsert(approval)
        pendingApprovals[conn.projectID, default: []].append(approval)

        let id = approval.id
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(timeout, 0) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.expireApproval(id)
        }
        let decided = await withCheckedContinuation { (continuation: CheckedContinuation<WriteApproval, Never>) in
            ApprovalWaiters.waiting[id] = continuation
        }
        timer.cancel()
        return decided
    }

    /// The operator's answer to a pending approval (`note` goes back to the
    /// agent with it).
    public func decide(_ approvalID: UUID, approve: Bool, note: String?) {
        guard var approval = takePending(approvalID) else { return }
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        approval.note = trimmed?.isEmpty == false ? trimmed : nil
        approval.decidedAt = Date()
        guard approve else {
            approval.status = .denied
            finish(approval)
            return
        }
        approval.status = .approved
        try? repository?.upsert(approval)
        let plan = ApprovedScript(SQLScript.split(approval.sql))
        approvalRuns[approval.projectID, default: []].append(ApprovalRun(approval: approval, statementCount: plan.statements.count))
        Task { @MainActor in
            var ran = approval
            let started = Date()
            do {
                let run = try await runApproved(plan, approvalID: approval.id, on: approval.connectionID)
                ran.outcome = Self.outcomeText(run)
                try? repository?.addHistory(projectID: approval.projectID, connectionID: approval.connectionID, sql: approval.sql,
                                            durationMs: run.duration * 1000, outcome: ran.outcome ?? "")
            } catch {
                let cancelled = (error as? ScriptFailure)?.error.sqlState == "57014"
                let message = (error as? ScriptFailure)?.error.errorDescription ?? error.localizedDescription
                let undone = plan.ownsTransaction ? "the open transaction was rolled back" : "rolled back, nothing was written"
                ran.status = .failed
                ran.outcome = cancelled ? "Cancelled after \(Self.elapsed(since: started)); \(undone)." : "\(message) (\(undone))"
                try? repository?.addHistory(projectID: approval.projectID, connectionID: approval.connectionID, sql: approval.sql,
                                            durationMs: Date().timeIntervalSince(started) * 1000,
                                            outcome: cancelled ? "cancelled" : "failed: \(message)")
            }
            updateRun(approval.id) {
                $0.phase = .finished(succeeded: ran.status == .approved, outcome: ran.outcome ?? "")
                $0.current = nil
                $0.finishedAt = Date()
            }
            finish(ran)
        }
    }

    /// Stops the approved write running now: the statement is cancelled on
    /// the server and the transaction rolls back.
    public func cancelApprovalRun(_ approvalID: UUID) {
        guard let run = approvalRun(approvalID), run.phase == .running else { return }
        updateRun(approvalID) { $0.phase = .cancelling }
        Task { @MainActor in
            guard let s = try? await session(run.approval.connectionID, role: .background) else { return }
            await s.cancel()
        }
    }

    /// Closes a finished run's sheet.
    public func dismissApprovalRun(_ approvalID: UUID) {
        for (projectID, list) in approvalRuns where list.contains(where: { $0.id == approvalID && $0.isFinished }) {
            approvalRuns[projectID]?.removeAll { $0.id == approvalID }
        }
    }

    public func approvalRun(_ approvalID: UUID) -> ApprovalRun? {
        approvalRuns.values.lazy.flatMap { $0 }.first { $0.id == approvalID }
    }

    private func updateRun(_ approvalID: UUID, _ change: (inout ApprovalRun) -> Void) {
        for (projectID, list) in approvalRuns {
            if let i = list.firstIndex(where: { $0.id == approvalID }) {
                change(&approvalRuns[projectID]![i])
                return
            }
        }
    }

    private func reportProgress(_ approvalID: UUID, done: Int, current: String?) {
        updateRun(approvalID) {
            $0.completed = done
            $0.current = current.map(ApprovedScript.headline)
        }
    }

    /// `42s`, `3m 05s`.
    public static func elapsed(since date: Date, to end: Date = Date()) -> String {
        let s = max(0, Int(end.timeIntervalSince(date)))
        return s < 60 ? "\(s)s" : String(format: "%dm %02ds", s / 60, s % 60)
    }

    /// The statements one at a time on the background session, so the
    /// sheet can say which one is running. Inside our `BEGIN … COMMIT`
    /// (`ROLLBACK` when one fails): all of it or nothing. A script with
    /// transaction control of its own inside runs as written; a failure
    /// then rolls back the transaction still open.
    private func runApproved(_ plan: ApprovedScript, approvalID: UUID, on connectionID: UUID) async throws -> QueryRun {
        // `exclusive`: the transaction holds the background session, so no
        // other caller's statement runs inside it (or ends it).
        let s = try await session(connectionID, role: .background)
        let progress: @Sendable (Int, String?) async -> Void = { [weak self] done, current in
            guard let self else { return }
            await self.reportProgress(approvalID, done: done, current: current)
        }
        return try await s.exclusive { s in
            let started = Date()
            var merged = QueryRun(statements: [], duration: 0, startedAt: started)
            if !plan.ownsTransaction { _ = try await s.run("BEGIN", rowLimit: nil) }
            do {
                for (i, statement) in plan.statements.enumerated() {
                    await progress(i, statement)
                    let run = try await s.run(statement, rowLimit: 50)
                    merged.statements += run.statements
                    merged.notices += run.notices
                }
                if !plan.ownsTransaction {
                    await progress(plan.statements.count, "COMMIT")
                    _ = try await s.run("COMMIT", rowLimit: nil)
                }
                merged.duration = Date().timeIntervalSince(started)
                return merged
            } catch {
                _ = try? await s.run("ROLLBACK", rowLimit: nil)
                throw error
            }
        }
    }

    /// `UPDATE 1204 · INSERT 0 3 · 91 ms`.
    static func outcomeText(_ run: QueryRun) -> String {
        let tags = run.statements.map(\.commandTag).filter { !$0.isEmpty }
        let ms = Int((run.duration * 1000).rounded())
        return (tags.isEmpty ? ["done"] : tags).joined(separator: " · ") + " · \(ms) ms"
    }

    private func expireApproval(_ id: UUID) {
        guard var approval = takePending(id) else { return }
        approval.status = .expired
        approval.outcome = "No decision within the wait; nothing ran."
        approval.decidedAt = Date()
        finish(approval)
    }

    /// Removes a pending approval from the published list (nil when it is
    /// no longer pending: decided, expired, or unknown).
    private func takePending(_ id: UUID) -> WriteApproval? {
        for (projectID, list) in pendingApprovals {
            if let i = list.firstIndex(where: { $0.id == id }) {
                let approval = list[i]
                pendingApprovals[projectID]?.remove(at: i)
                return approval
            }
        }
        return nil
    }

    private func finish(_ approval: WriteApproval) {
        try? repository?.upsert(approval)
        ApprovalWaiters.waiting.removeValue(forKey: approval.id)?.resume(returning: approval)
    }

    // MARK: Inbox

    public func addInboxItem(_ item: InboxItem) {
        load(projectID: item.projectID)
        try? repository?.upsert(item)
        var list = inbox[item.projectID] ?? []
        list.removeAll { $0.id == item.id }
        if item.status == .open { list.insert(item, at: 0) }
        inbox[item.projectID] = list
    }

    public func setInboxStatus(_ itemID: UUID, _ status: InboxItem.Status) {
        guard var item = inboxItem(itemID) else { return }
        item.status = status
        item.updatedAt = Date()
        addInboxItem(item)
    }

    /// Turns an Inbox item into a saved query file (status `.kept`).
    public func keepInboxItem(_ itemID: UUID, folder: String?) throws -> SavedQuery {
        guard let item = inboxItem(itemID) else { throw DatabaseClientError("No such Inbox item.") }
        let trimmedFolder = folder?.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = SavedQuery(
            id: "",
            name: item.title,
            folder: trimmedFolder?.isEmpty == false ? trimmedFolder : "Inbox",
            description: item.note,
            connectionName: item.connectionID.flatMap { connection($0)?.name },
            sql: item.sql,
            parameters: item.parameters
        )
        let saved = try writeQuery(query, projectID: item.projectID, author: .agent(name: item.origin.name, project: item.origin.projectName))
        setInboxStatus(itemID, .kept)
        return saved
    }

    func inboxItem(_ id: UUID) -> InboxItem? {
        inbox.values.lazy.flatMap { $0 }.first { $0.id == id } ?? (try? repository?.inboxItem(id)) ?? nil
    }

    // MARK: Saved queries (files under .orchestrator/queries/)

    /// Writes the file (keeping the previous text as a version first).
    public func saveQuery(_ query: SavedQuery, projectID: UUID, author: QueryAuthor) throws {
        _ = try writeQuery(query, projectID: projectID, author: author)
    }

    /// `saveQuery` returning what was written. An empty `id` is a new query
    /// (the id comes from folder + name); a query whose folder or name
    /// changed moves to its new path, the old text kept as a version.
    @discardableResult
    public func writeQuery(_ query: SavedQuery, projectID: UUID, author: QueryAuthor) throws -> SavedQuery {
        guard let root = projectRoot(projectID) else { throw DatabaseClientError("The project has no checkout for saved queries.") }
        let name = query.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw DatabaseClientError("A saved query needs a name.") }
        guard !query.sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DatabaseClientError("A saved query needs SQL.") }

        let fm = FileManager.default
        let newID = SavedQueryPaths.id(folder: query.folder, name: name)
        let oldURL = query.id.isEmpty ? nil : SavedQueryPaths.fileURL(projectRoot: root, id: query.id)
        let newURL = SavedQueryPaths.fileURL(projectRoot: root, id: newID)
        let previous = (oldURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) })
            ?? (try? String(contentsOf: newURL, encoding: .utf8))

        let types = Dictionary(query.parameters.map { ($0.name, $0.type) }, uniquingKeysWith: { first, _ in first })
        var saved = query
        saved.id = newID
        saved.name = name
        saved.parameters = SQLScript.parameters(query.sql).map { QueryParameter(name: $0, type: types[$0] ?? nil) }
        saved.author = author
        saved.updatedAt = Date()
        let text = SavedQueryFile.render(saved)
        if let previous, previous == text { return saved }

        if let previous { try repository?.addVersion(projectID: projectID, queryID: newID, fileText: previous, author: author) }
        try fm.createDirectory(at: newURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: newURL, atomically: true, encoding: .utf8)
        if let oldURL, oldURL.standardizedFileURL != newURL.standardizedFileURL, fm.fileExists(atPath: oldURL.path) {
            if let previous { try? repository?.addVersion(projectID: projectID, queryID: query.id, fileText: previous, author: author) }
            try? fm.removeItem(at: oldURL)
            removeEmptyFolders(from: oldURL.deletingLastPathComponent(), root: root)
            if let presets = try? repository?.presets(projectID: projectID, queryID: query.id), !presets.isEmpty {
                try? repository?.setPresets(presets, projectID: projectID, queryID: newID)
            }
        }
        reloadSavedQueries(projectID: projectID)
        return saved
    }

    public func deleteQuery(_ queryID: String, projectID: UUID, author: QueryAuthor) throws {
        guard let root = projectRoot(projectID) else { throw DatabaseClientError("The project has no checkout for saved queries.") }
        let url = SavedQueryPaths.fileURL(projectRoot: root, id: queryID)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw DatabaseClientError("No saved query \(queryID).") }
        try repository?.addVersion(projectID: projectID, queryID: queryID, fileText: text, author: author)
        try FileManager.default.removeItem(at: url)
        removeEmptyFolders(from: url.deletingLastPathComponent(), root: root)
        reloadSavedQueries(projectID: projectID)
    }

    public func versions(of queryID: String, projectID: UUID) -> [SavedQueryVersion] {
        (try? repository?.versions(projectID: projectID, queryID: queryID)) ?? []
    }

    /// Puts an earlier text back (the current one becomes a version too,
    /// so a restore can be undone).
    public func restore(_ version: SavedQueryVersion) throws {
        guard let root = projectRoot(version.projectID) else { throw DatabaseClientError("The project has no checkout for saved queries.") }
        let url = SavedQueryPaths.fileURL(projectRoot: root, id: version.queryID)
        if let current = try? String(contentsOf: url, encoding: .utf8) {
            if current == version.fileText { return }
            try repository?.addVersion(projectID: version.projectID, queryID: version.queryID, fileText: current, author: .user)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try version.fileText.write(to: url, atomically: true, encoding: .utf8)
        reloadSavedQueries(projectID: version.projectID)
    }

    public func presets(projectID: UUID, queryID: String) -> [QueryPreset] {
        (try? repository?.presets(projectID: projectID, queryID: queryID)) ?? []
    }

    public func setPresets(_ presets: [QueryPreset], projectID: UUID, queryID: String) {
        try? repository?.setPresets(presets, projectID: projectID, queryID: queryID)
    }

    /// A saved query of the project by id (path) or, case-insensitively, name.
    public func savedQuery(_ idOrName: String, projectID: UUID) -> SavedQuery? {
        load(projectID: projectID)
        let list = savedQueries[projectID] ?? []
        return list.first { $0.id == idOrName }
            ?? list.first { $0.name.caseInsensitiveCompare(idOrName) == .orderedSame }
    }

    /// Deletes folders left empty under `.orchestrator/queries/` (never the
    /// queries directory itself).
    private func removeEmptyFolders(from dir: URL, root: String) {
        let top = SavedQueryPaths.directory(projectRoot: root).standardizedFileURL.path
        var current = dir.standardizedFileURL
        let fm = FileManager.default
        while current.path.hasPrefix(top + "/"),
              let items = try? fm.contentsOfDirectory(atPath: current.path), items.filter({ $0 != ".DS_Store" }).isEmpty {
            try? fm.removeItem(at: current)
            current = current.deletingLastPathComponent()
        }
    }
}

/// How an approved script runs: its statements, and whether it brings
/// transaction control of its own (then it runs as written, not inside
/// ours). A script wrapped in its own `BEGIN … COMMIT` is unwrapped.
struct ApprovedScript: Sendable {
    let statements: [String]
    let ownsTransaction: Bool

    init(_ all: [String]) {
        if let body = DryRun.unwrapped(all) {
            statements = body
            ownsTransaction = false
        } else {
            statements = all
            ownsTransaction = true
        }
    }

    /// The statement's first line that isn't a comment, for the progress
    /// line (`UPDATE invoicing_contracts c`).
    static func headline(_ statement: String) -> String {
        let line = statement.split(separator: "\n").lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("--") } ?? statement
        return line.count > 90 ? String(line.prefix(90)) + "…" : line
    }
}

/// The suspended `requestApproval` calls, by approval id. Approval ids are
/// UUIDs, so one table serves every store (the app has one; tests make
/// several).
@MainActor
enum ApprovalWaiters {
    static var waiting: [UUID: CheckedContinuation<WriteApproval, Never>] = [:]
}
