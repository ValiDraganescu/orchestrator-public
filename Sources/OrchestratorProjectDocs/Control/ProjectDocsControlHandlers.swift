import Foundation
import OrchestratorCore
import OrchestratorShared

// Control-socket / MCP surface of Project docs. Same seam as the `db_*`
// commands: built by the app at boot (`ProjectDocsWiring`), installed on
// `ControlServer.projectDocsHandlers`, one closure for every `docs_*`
// command. The caller's project is the socket's (`CommandContext.projectID`);
// `session_id` (added by `orc mcp`) names the caller's terminal.
//
// The rules (CLAUDE.md):
// - the docs folder is never a name in here: `DocsSettings` + `DocsCheckout.state`;
// - not `ready` → every command but `docs_info` is refused with the state and
//   where the operator sets the docs up;
// - git and file work run off the main actor (`work` is nonisolated async);
//   only the hooks touch the app's state;
// - results are compact JSON with snake_case keys; no argument is a path.

/// What the handlers need from the running app (`TerminalStore`). Filled in
/// `ProjectDocsWiring.makeHandlers`; tests pass closures.
public struct ProjectDocsHandlerHooks {
    /// The project's main checkout (the root's cwd).
    public var mainCheckout: @MainActor (UUID) -> String?
    /// Whether the session is still a terminal of the project.
    public var sessionExists: @MainActor (_ project: UUID, _ session: UUID) -> Bool
    /// The caller terminal's name as the operator sees it; signs its replies.
    public var callerName: @MainActor (UUID) -> String?

    public init(mainCheckout: @escaping @MainActor (UUID) -> String?,
                sessionExists: @escaping @MainActor (UUID, UUID) -> Bool = { _, _ in true },
                callerName: @escaping @MainActor (UUID) -> String? = { _ in nil }) {
        self.mainCheckout = mainCheckout
        self.sessionExists = sessionExists
        self.callerName = callerName
    }
}

public enum ProjectDocsControlHandlers {
    public typealias Handler = DatabaseCommandHandlers.Handler

    public static let commandNames: Set<String> = [
        "docs_info", "docs_feature_list", "docs_feature_create", "docs_feature_claim",
        "docs_kb_search", "docs_kb_show", "docs_kb_new", "docs_check",
        "docs_issues", "docs_issue_thread", "docs_comments", "docs_comment_reply", "docs_page_shot",
        "docs_project_tree",
        "docs_kb_usage",
    ]

    public static let defaultIssueLimit = 50
    public static let maxIssueLimit = 200
    public static let maxSearchLimit = 30

    /// - `settingsDirectory`: where `DocsSettings` live; nil is App Support.
    public static func make(hooks: ProjectDocsHandlerHooks, checkout: DocsCheckout = DocsCheckout(),
                            owners: FeatureOwners = FeatureOwners(), settingsDirectory: URL? = nil,
                            treeLoader: ProjectTreeLoader = ProjectTreeLoader(),
                            usage: KnowledgeUsageRecorder? = nil, reads: HomeworkReads? = nil) -> DatabaseCommandHandlers {
        DatabaseCommandHandlers(commands: commandNames) { req, ctx in
            guard commandNames.contains(req.cmd) else { throw CommandError("unknown command \(req.cmd)") }
            guard let root = hooks.mainCheckout(ctx.projectID) else {
                throw CommandError("\(req.cmd): this connection's project has no checkout")
            }
            // Everything the off-main work needs from the app, read here. No file IO on main:
            // the owners file is read and pruned off main, and main only says which of its
            // sessions are still terminals of the project.
            let caller = Caller(session: ctx.sessionID, name: ctx.sessionID.flatMap(hooks.callerName))
            let project = ctx.projectID, exists = hooks.sessionExists
            let alive = await liveOwners(owners, project: project) { ids in
                await MainActor.run { ids.filter { exists(project, $0) } }
            }
            return try await work(req, project: project, mainCheckout: URL(fileURLWithPath: root, isDirectory: true),
                                  caller: caller, owned: alive, checkout: checkout, owners: owners,
                                  settingsDirectory: settingsDirectory, treeLoader: treeLoader, usage: usage, reads: reads)
        }
    }

    /// Off main: reads the owners file, asks `alive` which of its sessions still exist, and
    /// clears the features of those that don't (a closed session's ownership goes). A claim
    /// made in between is never dropped: only sessions `alive` was asked about can go.
    nonisolated static func liveOwners(_ owners: FeatureOwners, project: UUID,
                                       alive: (Set<UUID>) async -> Set<UUID>) async -> [String: UUID] {
        let asked = Set(owners.all(project: project).values)
        guard !asked.isEmpty else { return [:] }
        let living = await alive(asked)
        return owners.prune(project: project) { living.contains($0) || !asked.contains($0) }
    }

    struct Caller: Sendable {
        let session: UUID?
        let name: String?

        /// How the caller signs a reply: its terminal's name, never the operator's.
        var author: String {
            guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  name != CommentStore.operatorAuthor else { return CommentStore.agentAuthor }
            return name
        }
    }

    // Nonisolated and async: runs on the global executor, never on main.
    static func work(_ req: Request, project: UUID, mainCheckout: URL, caller: Caller, owned: [String: UUID],
                     checkout: DocsCheckout, owners: FeatureOwners, settingsDirectory: URL?,
                     treeLoader: ProjectTreeLoader = ProjectTreeLoader(),
                     usage: KnowledgeUsageRecorder? = nil, reads: HomeworkReads? = nil) async throws -> AnyCodable? {
        let state = await DocsStateCache.refresh(projectID: project, mainCheckout: mainCheckout,
                                                 checkout: checkout, settingsDirectory: settingsDirectory)
        if req.cmd == "docs_info" {
            var out = info(state)
            if case .ready = state, let left = await leftoversInfo(mainCheckout: mainCheckout, project: project,
                                                                  checkout: checkout, settingsDirectory: settingsDirectory) {
                out["leftovers"] = left
            }
            return AnyCodable(out)
        }
        guard case .ready(let docs) = state else {
            throw CommandError("\(req.cmd): this project's docs are not ready (state: \(stateName(state))). \(notReadyAdvice(state)) Until then only docs_info answers.")
        }
        let args = req.args ?? [:]
        let note = KnowledgeUsageNote(usage: usage, reads: reads, project: project, caller: caller)   // analytics, read lists
        do {
            switch req.cmd {
            case "docs_feature_list": return AnyCodable(featureList(docs, caller: caller, owned: owned))
            case "docs_feature_create": return AnyCodable(try featureCreate(args, docs))
            case "docs_feature_claim":
                return AnyCodable(try featureClaim(args, docs, project: project, caller: caller, owners: owners))
            case "docs_kb_search": return AnyCodable(note.search(try kbSearch(args, docs), query: string(args, "query")))
            case "docs_kb_show": return AnyCodable(note.open(try kbShow(args, docs)))
            case "docs_kb_new": return AnyCodable(note.write(try kbNew(args, docs)))
            case "docs_check": return AnyCodable(note.check(check(docs)))
            case "docs_issues": return AnyCodable(issues(args, docs))
            case "docs_issue_thread": return AnyCodable(try issueThread(args, docs))
            case "docs_comments": return AnyCodable(try comments(args, docs))
            case "docs_comment_reply": return AnyCodable(try commentReply(args, docs, caller: caller))
            case "docs_page_shot":
                return AnyCodable(try await pageShot(args, docs, project: project, mainCheckout: mainCheckout))
            case "docs_project_tree":
                return AnyCodable(try await ProjectTreeCommand.run(args, docs, mainCheckout: mainCheckout, loader: treeLoader))
            case "docs_kb_usage":
                return AnyCodable(try await KnowledgeUsageCommand.run(args, docs, project: project, usage: usage, reads: reads))
            default: throw CommandError("unknown command \(req.cmd)")
            }
        } catch let error as ProjectTreeError {
            throw CommandError("\(req.cmd): \(ProjectTreeCommand.message(error))")
        } catch let error as DocsModelError {
            throw CommandError("\(req.cmd): \(error.errorDescription ?? "\(error)")")
        } catch let error as DocsPageShotError {
            throw CommandError("\(req.cmd): \(error.errorDescription ?? "\(error)")")
        }
    }

    // MARK: docs_info

    static func stateName(_ state: DocsCheckout.State) -> String {
        switch state {
        case .notSetUp: return "not_set_up"
        case .legacyFolderOnMain: return "legacy_folder_on_main"
        case .ready: return "ready"
        }
    }

    static func notReadyAdvice(_ state: DocsCheckout.State) -> String {
        switch state {
        case .legacyFolderOnMain:
            return "The docs are still tracked on the default branch; the operator moves them in Library ▸ Features."
        default:
            return "The operator sets them up in Library ▸ Features."
        }
    }

    static func info(_ state: DocsCheckout.State) -> [String: Any] {
        var out: [String: Any] = ["state": stateName(state), "branch": ProjectDocs.branch]
        guard case .ready(let docs) = state else {
            out["message"] = "This project's docs are not ready. \(notReadyAdvice(state)) Don't create or edit docs files anywhere until then; tell the operator."
            return out
        }
        out["path"] = docs.path
        out["features_path"] = docs.appendingPathComponent("features").path
        out["knowledge_path"] = docs.appendingPathComponent("knowledge").path
        out["issues_path"] = docs.appendingPathComponent("issues").path
        out["profile_path"] = docs.appendingPathComponent(DocsProfile.fileName).path
        out["profile_exists"] = DocsProfile.load(docs: docs).exists
        out["rules"] = "Edit the docs as plain files under `path`, from any worktree. Never a copy in your worktree, never git in that folder: the app commits to `\(ProjectDocs.branch)` on its own. knowledge/INDEX.md is generated."
        return out
    }

    /// How many paths `docs_info.leftovers` lists per kind.
    public static let maxLeftoverPaths = 40

    /// `docs_info.leftovers`: what the migration left behind in the code, for an agent to
    /// clean up. Nil when the project was never migrated, or nothing is left.
    static func leftoversInfo(mainCheckout: URL, project: UUID, checkout: DocsCheckout, settingsDirectory: URL?) async -> [String: Any]? {
        guard await checkout.wasMigrated(mainCheckout: mainCheckout) else { return nil }
        let settings = DocsSettings.load(projectID: project, directory: settingsDirectory)
        let left = await checkout.leftovers(mainCheckout: mainCheckout, folder: settings.folder)
        return left.isEmpty ? nil : leftoversDict(left)
    }

    static func leftoversDict(_ left: DocsLeftovers) -> [String: Any] {
        let legacy = left.legacyFolder
        func rows(_ mentions: [DocsLeftovers.Mention]) -> [[String: Any]] {
            mentions.prefix(maxLeftoverPaths).map { mention in
                var row: [String: Any] = ["path": mention.path, "lines": Array(mention.lines.prefix(10)), "line_count": mention.lines.count]
                if mention.readsFile { row["reads_file_lines"] = Array(mention.readingLines.prefix(10)) }
                return row
            }
        }
        var out: [String: Any] = [
            "legacy_folder": legacy,
            "scanned": left.scanned,
            "note": "The docs moved from \(legacy)/ on the default branch to the docs folder (`path`). These tracked files still point at \(legacy)/features/, \(legacy)/knowledge/ or \(legacy)/issues/. Nothing was edited: fix them in a code branch. \(DocsLeftovers.readsFileCaveat).",
            "mention_files": left.mentions.count,
        ]
        if !left.readers.isEmpty {
            out["reads_file"] = rows(left.readers)
            out["reads_file_note"] = "These read a file that is gone from the default branch: they fail at run or test time. Fix first."
        }
        let others = left.mentions.filter { !$0.readsFile }
        if !others.isEmpty {
            out["mentions"] = rows(others)
            if others.count > maxLeftoverPaths { out["mentions_truncated"] = others.count - maxLeftoverPaths }
        }
        if !left.imports.isEmpty {
            out["claude_imports"] = left.imports
            out["claude_imports_note"] = "Remove the line `@\(legacy)/knowledge/INDEX.md`: the app puts the index into every agent's prompt."
        }
        if let skill = left.supervisorSkill {
            out["supervisor_skill"] = ["path": skill.path, "tracked_files": skill.trackedFiles,
                                       "note": "The project-local supervisor skill (and its web app) is replaced by the bundled orc-supervisor skill and Library ▸ Features."]
        }
        if !left.skillMentions.isEmpty { out["supervisor_skill_mentions"] = rows(left.skillMentions) }
        return out
    }

    // MARK: Features

    static func featureList(_ docs: URL, caller: Caller, owned: [String: UUID]) -> [String: Any] {
        let features = FeatureCatalog(docs: docs).list()
        return [
            "features": features.map { feature -> [String: Any] in
                var row: [String: Any] = ["id": feature.id, "title": feature.title, "started": feature.started,
                                          "status": feature.status, "done": feature.isDone]
                if let owner = owned[feature.id] {
                    row["owner"] = owner.uuidString
                    if owner == caller.session { row["owned_by_you"] = true }
                }
                return row
            },
            "count": features.count,
        ]
    }

    static func featureCreate(_ args: [String: AnyCodable], _ docs: URL) throws -> [String: Any] {
        let id = try required(args, "feature")
        let catalog = FeatureCatalog(docs: docs)
        let creation = try catalog.create(feature: id, title: string(args, "title"), summary: string(args, "summary"))
        var out: [String: Any] = ["feature": id, "path": creation.folder.path, "written": creation.written]
        if !creation.kept.isEmpty { out["kept"] = creation.kept }
        out["next"] = creation.written.isEmpty
            ? "The folder had every template file already; nothing was changed."
            : "Fill in feature.md, then claim the feature with docs_feature_claim so the operator's comments reach you."
        return out
    }

    static func featureClaim(_ args: [String: AnyCodable], _ docs: URL, project: UUID, caller: Caller,
                             owners: FeatureOwners) throws -> [String: Any] {
        let id = try required(args, "feature")
        guard let session = caller.session else {
            throw CommandError("docs_feature_claim: no session_id — only an Orchestrator agent terminal can own a feature")
        }
        _ = try FeatureCatalog(docs: docs).existingFolder(of: id)
        let previous = owners.set(feature: id, session: session, project: project)
        let open = try CommentStore(docs: docs).list(feature: id, openOnly: true)
        var out: [String: Any] = [
            "feature": id,
            "owner": session.uuidString,
            "open_comments": open.map(commentDict),
            "note": "The operator's comments on this feature now arrive in your channel as tasks. Answer each with docs_comment_reply.",
        ]
        if let previous { out["previous_owner"] = previous.uuidString }
        return out
    }

    // MARK: Knowledge base

    static func kbSearch(_ args: [String: AnyCodable], _ docs: URL) throws -> [String: Any] {
        let query = try required(args, "query")
        let limit = min(max(int(args, "limit") ?? 10, 1), maxSearchLimit)
        let hits = KnowledgeBase(docs: docs).search(query, limit: limit)
        var out: [String: Any] = [
            "hits": hits.map { hit -> [String: Any] in
                var row: [String: Any] = ["slug": hit.slug, "title": hit.title, "summary": hit.summary, "area": hit.area]
                if !hit.line.isEmpty { row["line"] = hit.line }
                return row
            },
            "count": hits.count,
        ]
        if hits.isEmpty { out["message"] = "Nothing matches. Try other words, or read knowledge/INDEX.md." }
        return out
    }

    static func kbShow(_ args: [String: AnyCodable], _ docs: URL) throws -> [String: Any] {
        let slug = try required(args, "slug")
        let base = KnowledgeBase(docs: docs)
        guard let shown = base.show(slug) else {
            let close = base.search(slug.replacingOccurrences(of: "-", with: " "), limit: 3).map(\.slug)
            throw CommandError("docs_kb_show: no knowledge document \(slug)"
                + (close.isEmpty ? " (docs_kb_search finds them)" : " (close: \(close.joined(separator: ", ")))"))
        }
        let document = shown.document
        return [
            "slug": document.slug, "title": document.title, "summary": document.summary, "area": document.area,
            "path": base.folder.appendingPathComponent(document.slug + ".md").path,
            "text": shown.text,
            "linked_from": shown.linkedFrom.map { ["slug": $0.slug, "title": $0.title] },
        ]
    }

    static func kbNew(_ args: [String: AnyCodable], _ docs: URL) throws -> [String: Any] {
        let slug = try required(args, "slug")
        let creation = try KnowledgeBase(docs: docs).new(
            slug: slug, title: string(args, "title") ?? "", summary: string(args, "summary") ?? "", area: string(args, "area") ?? "")
        var out: [String: Any] = [
            "slug": slug, "path": creation.file.path,
            "next": "Write the body in that file, and link the document from at least one related document.",
        ]
        if !creation.closeMatches.isEmpty {
            out["close_matches"] = creation.closeMatches
            out["warning"] = "These documents look close. If one covers the topic, delete the new file and update that one."
        }
        return out
    }

    static func check(_ docs: URL) -> [String: Any] {
        let result = KnowledgeBase(docs: docs).check()
        return ["clean": result.isClean, "problems": result.problems.map(\.line), "warnings": result.warnings.map(\.line)]
    }

    // MARK: Issues

    static func issues(_ args: [String: AnyCodable], _ docs: URL) -> [String: Any] {
        let archive = args["archive"]?.bool ?? false
        var tags: [String] = []
        if let list = args["tags"]?.value as? [Any] {
            tags = list.compactMap { $0 as? String }.flatMap(IssueTags.parseFilter)
        } else if let text = string(args, "tags") {
            tags = IssueTags.parseFilter(text)
        }
        let limit = min(max(int(args, "limit") ?? defaultIssueLimit, 1), maxIssueLimit)
        let rows = IssueTracker(docs: docs).rows(archive: archive, tags: tags, query: string(args, "q") ?? "")
        var out: [String: Any] = [
            "source": archive ? IssueTracker.archiveFile : IssueTracker.openFile,
            "issues": rows.prefix(limit).map { row -> [String: Any] in
                var item: [String: Any] = ["id": row.id, "title": row.title, "severity": row.severity, "state": row.state]
                if !row.area.isEmpty { item["area"] = row.area }
                if !row.worker.isEmpty { item["worker"] = row.worker }
                if !row.tags.isEmpty { item["tags"] = row.tags }
                return item
            },
            "total": rows.count,
        ]
        if rows.count > limit {
            out["truncated"] = true
            out["note"] = "Showing \(limit) of \(rows.count): narrow with tags / q, or raise limit (max \(maxIssueLimit))."
        }
        return out
    }

    static func issueThread(_ args: [String: AnyCodable], _ docs: URL) throws -> [String: Any] {
        let id = try required(args, "id")
        let tracker = IssueTracker(docs: docs)
        let wanted = id.lowercased()
        let row = (tracker.rows() + tracker.rows(archive: true)).first { $0.id.lowercased() == wanted }
        guard let thread = tracker.thread(id: id) else {
            if let row {
                return ["id": row.id, "title": row.title, "state": row.state, "needs": row.needs, "done_when": row.doneWhen,
                        "thread": NSNull(), "message": "The row has no thread in issues/\(IssueTracker.threadsFile) yet."]
            }
            throw CommandError("docs_issue_thread: no issue \(id) (docs_issues lists them; `archive: true` for closed ones)")
        }
        var out: [String: Any] = ["id": thread.id, "title": thread.title, "status": thread.status,
                                  "resolved": thread.isResolved, "thread": thread.markdown]
        if !thread.task.isEmpty { out["task"] = thread.task }
        if let row {
            out["state"] = row.state
            if !row.needs.isEmpty { out["needs"] = row.needs }
            if !row.doneWhen.isEmpty { out["done_when"] = row.doneWhen }
        }
        return out
    }

    // MARK: Comments

    static func commentDict(_ comment: DocComment) -> [String: Any] {
        var out: [String: Any] = [
            "id": comment.id, "at": comment.at, "author": comment.author, "points_at": comment.anchor.summary,
            "body": comment.body, "status": comment.status.rawValue,
        ]
        var anchor: [String: Any] = [:]
        for (key, value) in [("tab", comment.anchor.tab), ("screen", comment.anchor.screen),
                             ("heading", comment.anchor.heading), ("text", comment.anchor.text)] {
            if let value, !value.isEmpty { anchor[key] = value }
        }
        if !anchor.isEmpty { out["anchor"] = anchor }
        if comment.isWaitingForAgent { out["waiting_for_agent"] = true }
        if !comment.replies.isEmpty {
            out["replies"] = comment.replies.map { ["at": $0.at, "author": $0.author, "body": $0.body] }
        }
        return out
    }

    static func comments(_ args: [String: AnyCodable], _ docs: URL) throws -> [String: Any] {
        let feature = try required(args, "feature")
        let list = try CommentStore(docs: docs).list(feature: feature, openOnly: args["open_only"]?.bool ?? false)
        return [
            "feature": feature,
            "comments": list.map(commentDict),
            "count": list.count,
            "waiting_for_agent": list.filter(\.isWaitingForAgent).map(\.id),
        ]
    }

    static func commentReply(_ args: [String: AnyCodable], _ docs: URL, caller: Caller) throws -> [String: Any] {
        let feature = try required(args, "feature")
        let id = try required(args, "id")
        let text = try required(args, "text")
        let comment = try CommentStore(docs: docs).reply(feature: feature, id: id, text: text, author: caller.author,
                                                         resolve: args["resolve"]?.bool ?? false)
        return ["feature": feature, "id": comment.id, "status": comment.status.rawValue, "replies": comment.replies.count]
    }

    // MARK: docs_page_shot

    /// The arguments checked off main, the page drawn on the main actor (`DocsPageShooter`).
    static func pageShot(_ args: [String: AnyCodable], _ docs: URL, project: UUID, mainCheckout: URL) async throws -> [String: Any] {
        let plan = try DocsPageShotPlan.make(
            projectID: project, mainCheckout: mainCheckout, docs: docs, path: try required(args, "path"),
            width: int(args, "width"), theme: string(args, "theme"), fullPage: args["full_page"]?.bool, output: string(args, "output"))
        let shot = try await DocsPageShooter.shared.shoot(plan)
        var out: [String: Any] = [
            "file": shot.file.path, "width": shot.width, "height": shot.height, "theme": shot.theme, "cut": shot.cut,
        ]
        var notes: [String] = []
        if shot.cut {
            notes.append("The page is \(shot.pageHeight) px tall; the picture stops at \(shot.height) px.")
        }
        if !shot.settled {
            notes.append("Fonts or images were still loading when the picture was taken.")
        }
        if !notes.isEmpty { out["note"] = notes.joined(separator: " ") }
        return out
    }

    // MARK: Arguments

    static func string(_ args: [String: AnyCodable], _ key: String) -> String? {
        guard let value = args[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    static func required(_ args: [String: AnyCodable], _ key: String) throws -> String {
        guard let value = string(args, key) else { throw CommandError("`\(key)` is required") }
        return value
    }

    static func int(_ args: [String: AnyCodable], _ key: String) -> Int? {
        args[key]?.int ?? args[key]?.double.map { Int($0) }
    }
}
