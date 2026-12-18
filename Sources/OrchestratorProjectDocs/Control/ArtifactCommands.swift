import Foundation
import OrchestratorCore
import OrchestratorShared

/// The `artifact_*` socket commands (MCP surface in `Sources/orc/ProjectDocsTools.swift`): an
/// agent makes an artifact, shapes its database and reads or changes its data, from any checkout
/// or worktree of the project. Run by `ProjectDocsControlHandlers.work` once the docs are ready.
enum ArtifactCommands {
    static let names: Set<String> = [
        "artifact_list", "artifact_create", "artifact_schema", "artifact_query", "artifact_exec", "artifact_migrate",
    ]

    /// How a page talks to its database; `artifact_create` returns it, the tool descriptions point at it.
    static let pageAPI = """
    The page gets `window.orc` from Orchestrator (no script tag needed; it only exists when the page is open in Orchestrator): \
    `await orc.query(name, params)` runs a query of queries.json (a read → {columns, rows, count, truncated?}; one marked "write": true → \
    {changes, last_insert_rowid}, in a transaction); `await orc.select(sql, params)` runs any SQL that only reads; \
    `await orc.batch([{name, params}, …])` runs named writes in one transaction; `await orc.schema()`; `orc.onChange(fn)` is called \
    after every write to the data (the page's, an agent's, another open view's), so re-run your reads there. `params` is an object \
    for :name parameters or an array for ?. A failed call rejects with SQLite's message. Keep every write in queries.json as a named \
    query; never build SQL from text the page shows. The schema is migrations/NNN-name.sql, applied once each in name order before \
    any call (the database is copied aside first); never edit one that ran, add the next. The page can be several files \
    (index.html, *.js, *.css, images) in the artifact folder; it can't load anything from the network. \
    Several pages: the viewer is a small browser (back, forward, an address bar that lists the pages), so give each page its \
    own address: plain links between .html files of the folder (`<a href="reports/q3.html">`, every page gets `window.orc`), \
    or one app that routes itself with the hash (`#/orders/42`, the simplest) or `history.pushState` to a path with no \
    extension (`/orders`, served index.html; read the route from `location`). Keep the route in the address and render \
    from it on load: a change to the artifact's files reloads the page that is open, at its address. Name the pages the \
    address bar offers in artifact.json: `"pages": [{"path": "#/orders", "title": "Orders"}, …]` (every .html file is \
    offered with its <title> anyway). \
    Look at it with docs_page_shot path artifacts/<slug>/index.html.
    """

    static func run(_ req: Request, args: [String: AnyCodable], docs: URL, project: UUID,
                    store: ArtifactDataStore = .shared) async throws -> [String: Any] {
        let catalog = ArtifactCatalog(docs: docs)
        switch req.cmd {
        case "artifact_list":
            let list = catalog.list()
            return [
                "artifacts": list.map { artifact -> [String: Any] in
                    [
                        "slug": artifact.slug, "title": artifact.title, "summary": artifact.summary,
                        "path": artifact.folder.path, "has_page": artifact.hasPage,
                        "database": store.databaseURL(project: project, slug: artifact.slug).path,
                    ]
                },
                "count": list.count,
                "folder": catalog.folder.path,
            ]
        case "artifact_create":
            let slug = try ProjectDocsControlHandlers.required(args, "slug")
            let made = try catalog.create(slug: slug, title: ProjectDocsControlHandlers.string(args, "title"),
                                          summary: ProjectDocsControlHandlers.string(args, "summary"))
            var out: [String: Any] = [
                "slug": slug, "path": made.folder.path, "written": made.written,
                "database": store.databaseURL(project: project, slug: slug).path,
                "page_api": pageAPI,
                "next": "The starter is a working page over one table (items). Replace migrations/001-init.sql (it has not run yet), queries.json and index.html with the real thing; edit artifact.json's title and summary. The operator opens it from the Artifacts window on the right.",
            ]
            if !made.kept.isEmpty { out["kept"] = made.kept }
            return out
        case "artifact_schema":
            let slug = try ProjectDocsControlHandlers.required(args, "slug")
            return try await store.schema(project: project, docs: docs, slug: slug)
        case "artifact_query":
            let slug = try ProjectDocsControlHandlers.required(args, "slug")
            let limit = min(max(ProjectDocsControlHandlers.int(args, "limit") ?? ArtifactDataStore.agentDefaultRows, 1), ArtifactDataStore.agentMaxRows)
            let params = args["params"].map(\.value).flatMap { $0 is NSNull ? nil : $0 }
            if let name = ProjectDocsControlHandlers.string(args, "name") {
                return try await store.query(project: project, docs: docs, slug: slug, name: name, params: params, maxRows: limit, origin: "agent")
            }
            let sql = try ProjectDocsControlHandlers.required(args, "sql")
            return try await store.select(project: project, docs: docs, slug: slug, sql: sql, params: params, maxRows: limit)
        case "artifact_exec":
            let slug = try ProjectDocsControlHandlers.required(args, "slug")
            let sql = try ProjectDocsControlHandlers.required(args, "sql")
            let params = args["params"].map(\.value).flatMap { $0 is NSNull ? nil : $0 }
            return try await store.execute(project: project, docs: docs, slug: slug, sql: sql, params: params,
                                           maxRows: ArtifactDataStore.agentDefaultRows, origin: "agent")
        case "artifact_migrate":
            let slug = try ProjectDocsControlHandlers.required(args, "slug")
            let report = try await store.migrate(project: project, docs: docs, slug: slug)
            var out: [String: Any] = ["slug": slug, "applied": report.applied]
            if let backup = report.backup { out["backup"] = backup }
            if !report.editedAfterApplied.isEmpty {
                out["edited_after_applied"] = report.editedAfterApplied
                out["warning"] = "These migrations changed after they ran; they are not run again. Put the change in a new migration."
            }
            if report.applied.isEmpty { out["note"] = "Nothing to apply: every migration has run." }
            return out
        default:
            throw CommandError("unknown command \(req.cmd)")
        }
    }
}
