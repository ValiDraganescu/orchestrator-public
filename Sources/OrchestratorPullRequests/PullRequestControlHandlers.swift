import Foundation
import OrchestratorCore
import OrchestratorShared

// Control-socket / MCP surface of the Pull request review context. Same
// seam as `KnowledgeControlHandlers`: built by the app at boot, installed
// on `ControlServer.pullRequestHandlers`. Every command is project-scoped
// (the connection's project) and carries `session_id` (the caller's
// terminal, added by `orc mcp`) so the handler can find the review the
// reviewer belongs to.
//
// Wire shapes:
//
//   pr_context          { session_id }
//                       -> { number, title, author, base, head_sha, url,
//                            body, checks: [{name, status}], files: [{path,
//                            additions, deletions, status}], worktree_path,
//                            findings: [Finding] }
//   pr_list_findings    { session_id }           -> { findings: [Finding] }
//   pr_add_finding      { session_id, severity: blocking|should_fix|nit,
//                         title, path?, line?, body, evidence? }
//                       -> { finding: Finding, message }
//   pr_update_finding   { session_id, id, severity?, title?, path?, line?,
//                         body?, evidence? }      -> { finding, message }
//   pr_delete_finding   { session_id, id }        -> { ok: true }
//   pr_review_instructions { session_id? }       -> { instructions }
//                       (how to review: the shared text + the connection's
//                        project's extra, `ReviewInstructions.combined`; any
//                        terminal of the project may read it)
//
// Finding on the wire: { id, severity, title, path?, line?, body,
// evidence?, origin, included }.
//
// A caller whose session is not a reviewer terminal (or whose review is no
// longer active) gets a `CommandError` naming the problem — the MCP tools
// are only meaningful inside a review. `pr_update_finding` never touches
// `editedBody` or `included`: those are the operator's.

public enum PullRequestControlHandlers {
    public static func make(store: PullRequestStore) -> PullRequestCommandHandlers {
        PullRequestCommandHandlers(
            context: { req, ctx in try await context(req, ctx, store: store) },
            listFindings: { req, ctx in try await listFindings(req, ctx, store: store) },
            addFinding: { req, ctx in try await addFinding(req, ctx, store: store) },
            updateFinding: { req, ctx in try await updateFinding(req, ctx, store: store) },
            deleteFinding: { req, ctx in try await deleteFinding(req, ctx, store: store) },
            instructions: { req, ctx in try await instructions(req, ctx, store: store) }
        )
    }

    // MARK: Commands

    @MainActor
    static func context(_ req: Request, _ ctx: CommandContext, store: PullRequestStore) async throws -> AnyCodable? {
        let review = try reviewFor(ctx, store: store)
        let detail: PullRequestDetail
        do {
            detail = try await store.contextDetail(review: review)
        } catch {
            throw CommandError("could not read PR #\(review.number) from GitHub: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
        }
        var out: [String: Any] = [
            "number": review.number,
            "title": detail.summary.title,
            "author": detail.summary.author,
            "base": detail.summary.baseRef,
            "head_sha": review.headSHA,
            "url": detail.summary.url,
            "body": detail.body,
            "checks": detail.checks.map { ["name": $0.name, "status": $0.status.rawValue] as [String: Any] },
            "files": detail.files.map { ["path": $0.path, "additions": $0.additions, "deletions": $0.deletions, "status": $0.status] as [String: Any] },
            "findings": store.findings(for: review).map(findingDict),
        ]
        if let wt = review.worktreePath { out["worktree_path"] = wt }
        if let base = review.baseSHA { out["base_sha"] = base }
        return AnyCodable(out)
    }

    @MainActor
    static func listFindings(_ req: Request, _ ctx: CommandContext, store: PullRequestStore) async throws -> AnyCodable? {
        let review = try reviewFor(ctx, store: store)
        return AnyCodable(["findings": store.findings(for: review).map(findingDict)])
    }

    @MainActor
    static func addFinding(_ req: Request, _ ctx: CommandContext, store: PullRequestStore) async throws -> AnyCodable? {
        let review = try reviewFor(ctx, store: store)
        let args = req.args ?? [:]
        guard let rawSeverity = args["severity"]?.string?.trimmingCharacters(in: .whitespaces), !rawSeverity.isEmpty else {
            throw CommandError("severity required (blocking | should_fix | nit)")
        }
        guard let severity = parseSeverity(rawSeverity) else {
            throw CommandError("severity must be blocking, should_fix or nit (got '\(rawSeverity)')")
        }
        guard let title = args["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            throw CommandError("title required")
        }
        guard let body = args["body"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty else {
            throw CommandError("body required — the comment the author will read")
        }
        let path = args["path"]?.string
        let line = intArg(args["line"])
        if path == nil, line != nil {
            throw CommandError("line needs a path")
        }
        do {
            let finding = try store.addFinding(
                review: review,
                severity: severity,
                title: title,
                path: path,
                line: line,
                body: body,
                evidence: args["evidence"]?.string,
                origin: store.reviewerOrigin(for: review)
            )
            let where_ = finding.location.map { " at \($0)" } ?? ""
            return AnyCodable([
                "finding": findingDict(finding),
                "message": "Filed \(finding.severity.rawValue) finding \(finding.id.prefix(8))\(where_). The operator sees it now; keep going.",
            ] as [String: Any])
        } catch let e as PullRequestError {
            throw CommandError(e.errorDescription ?? "could not add finding")
        }
    }

    @MainActor
    static func updateFinding(_ req: Request, _ ctx: CommandContext, store: PullRequestStore) async throws -> AnyCodable? {
        let review = try reviewFor(ctx, store: store)
        let args = req.args ?? [:]
        let finding = try ownFinding(args, review: review, store: store)
        var severity: FindingSeverity?
        if let raw = args["severity"]?.string?.trimmingCharacters(in: .whitespaces), !raw.isEmpty {
            guard let s = parseSeverity(raw) else { throw CommandError("severity must be blocking, should_fix or nit (got '\(raw)')") }
            severity = s
        }
        let path: String?? = args["path"]?.string.map { Optional($0) }
        let line: Int?? = intArg(args["line"]).map { Optional($0) }
        do {
            let updated = try store.updateFinding(
                id: finding.id,
                severity: severity,
                title: args["title"]?.string,
                path: path,
                line: line,
                body: args["body"]?.string,
                editedBody: nil,
                evidence: args["evidence"]?.string.map { Optional($0) },
                included: nil
            )
            return AnyCodable([
                "finding": findingDict(updated),
                "message": "Updated finding \(updated.id.prefix(8)).",
            ] as [String: Any])
        } catch let e as PullRequestError {
            throw CommandError(e.errorDescription ?? "could not update finding")
        }
    }

    @MainActor
    static func deleteFinding(_ req: Request, _ ctx: CommandContext, store: PullRequestStore) async throws -> AnyCodable? {
        let review = try reviewFor(ctx, store: store)
        let finding = try ownFinding(req.args ?? [:], review: review, store: store)
        do {
            try store.deleteFinding(id: finding.id)
        } catch let e as PullRequestError {
            throw CommandError(e.errorDescription ?? "could not delete finding")
        }
        return AnyCodable(["ok": true])
    }

    @MainActor
    static func instructions(_ req: Request, _ ctx: CommandContext, store: PullRequestStore) async throws -> AnyCodable? {
        let projectID = ctx.projectID
        let name = store.terminals?.roots.first(where: { $0.id == projectID })?.displayTitle
        let instructions = store.instructions
        let text = await Task.detached { instructions.combined(projectID: projectID, projectName: name) }.value
        return AnyCodable(["instructions": text])
    }

    // MARK: Helpers

    @MainActor
    static func reviewFor(_ ctx: CommandContext, store: PullRequestStore) throws -> ReviewRecord {
        store.reconcileSessions()
        guard let sid = ctx.sessionID else {
            throw CommandError("session_id required — the pr_* tools identify the reviewer by its terminal")
        }
        guard let review = store.review(sessionID: sid), review.projectID == ctx.projectID else {
            throw CommandError("no pull-request review for this session — the pr_* tools are for reviewer terminals started from the Pull Requests tab")
        }
        guard review.status == .active || review.status == .starting else {
            throw CommandError("this review is \(review.status.rawValue); findings can no longer be filed")
        }
        return review
    }

    @MainActor
    static func ownFinding(_ args: [String: AnyCodable], review: ReviewRecord, store: PullRequestStore) throws -> Finding {
        guard let id = args["id"]?.string?.trimmingCharacters(in: .whitespaces), !id.isEmpty else {
            throw CommandError("id required")
        }
        let list = store.findings(for: review)
        if let exact = list.first(where: { $0.id == id }) { return exact }
        // Tolerate the 8-char prefix the `message` lines quote.
        let prefixed = list.filter { $0.id.lowercased().hasPrefix(id.lowercased()) }
        if prefixed.count == 1 { return prefixed[0] }
        throw CommandError("no finding '\(id)' on this review")
    }

    static func parseSeverity(_ raw: String) -> FindingSeverity? {
        let s = raw.lowercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
        switch s {
        case "blocking", "blocker", "block": return .blocking
        case "should_fix", "shouldfix", "should": return .shouldFix
        case "nit", "nitpick", "style": return .nit
        default: return FindingSeverity(rawValue: s)
        }
    }

    static func intArg(_ v: AnyCodable?) -> Int? {
        guard let v else { return nil }
        if let i = v.int { return i }
        if let d = v.double { return Int(d) }
        if let s = v.string { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    static func findingDict(_ f: Finding) -> [String: Any] {
        var d: [String: Any] = [
            "id": f.id,
            "severity": f.severity.rawValue,
            "title": f.title,
            "body": f.body,
            "origin": f.origin.rawValue,
            "included": f.included,
        ]
        if let p = f.path { d["path"] = p }
        if let l = f.line { d["line"] = l }
        if let e = f.evidence { d["evidence"] = e }
        return d
    }
}
