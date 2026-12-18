import Foundation
import OrchestratorCore

/// The artifacts' databases, one per artifact, kept by the app outside the docs folder:
/// `<App Support>/artifacts/<project id>/<slug>/data.sqlite`. Not in the docs folder because that
/// folder is watched and committed to git: every write would be a commit of a binary file and a
/// reload of every docs page. The files of an artifact (page, queries, migrations) are in the
/// docs folder; its data is here.
///
/// Every call runs on its database's own serial queue, never on the caller's thread, and first
/// applies the migrations not applied yet. A call that may have changed data posts `didChange`
/// on main, so every open view of the artifact hears about it (`window.orc.onChange`).
public final class ArtifactDataStore: @unchecked Sendable {
    public static let shared = ArtifactDataStore()

    /// Posted on main after a write. `userInfo`: `project` (UUID), `slug` (String), `origin`
    /// (`agent` or `page`).
    public static let didChange = Notification.Name("ArtifactDataStore.didChange")

    /// The most rows a page gets from one read.
    public static let pageRowLimit = 100_000
    /// An agent's default and largest row counts (`artifact_query`).
    public static let agentDefaultRows = 200
    public static let agentMaxRows = 5_000

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private let directory: URL?

    private final class Entry: @unchecked Sendable {
        let queue: DispatchQueue
        var database: ArtifactDatabase?
        init(label: String) { queue = DispatchQueue(label: label, qos: .userInitiated) }
    }

    /// - `directory`: where the databases go; nil is `<App Support>/artifacts`.
    public init(directory: URL? = nil) {
        self.directory = directory
    }

    public func databaseURL(project: UUID, slug: String) -> URL {
        (directory ?? Persistence.stateDirectory.appendingPathComponent("artifacts", isDirectory: true))
            .appendingPathComponent(project.uuidString.lowercased(), isDirectory: true)
            .appendingPathComponent(slug, isDirectory: true)
            .appendingPathComponent("data.sqlite")
    }

    // MARK: - Calls

    /// A query of `queries.json` by name: a read on the reader, a write in a transaction.
    public func query(project: UUID, docs: URL, slug: String, name: String, params: Any?, maxRows: Int = pageRowLimit,
                      origin: String) async throws -> [String: Any] {
        let (folder, queries) = try Self.queries(docs: docs, slug: slug)
        guard let query = queries[name] else { throw ArtifactError.noSuchQuery(name, known: queries.keys.sorted()) }
        let out = try await on(project: project, slug: slug, artifact: folder) { db in
            let result = query.write ? try db.write(query.sql, params: params, maxRows: maxRows)
                                     : try db.read(query.sql, params: params, maxRows: maxRows)
            return result.json(write: query.write)
        }
        if query.write { changed(project: project, slug: slug, origin: origin) }
        return out
    }

    /// Any SQL that only reads (the read-only connection refuses the rest).
    public func select(project: UUID, docs: URL, slug: String, sql: String, params: Any?, maxRows: Int) async throws -> [String: Any] {
        let folder = try ArtifactCatalog(docs: docs).existingFolder(of: slug)
        return try await on(project: project, slug: slug, artifact: folder) { db in
            try db.read(sql, params: params, maxRows: maxRows).json(write: false)
        }
    }

    /// Any SQL, on the writer, in one transaction (an agent's `artifact_exec`).
    public func execute(project: UUID, docs: URL, slug: String, sql: String, params: Any?, maxRows: Int,
                        origin: String) async throws -> [String: Any] {
        let folder = try ArtifactCatalog(docs: docs).existingFolder(of: slug)
        let out = try await on(project: project, slug: slug, artifact: folder) { db in
            try db.write(sql, params: params, maxRows: maxRows).json(write: true)
        }
        changed(project: project, slug: slug, origin: origin)
        return out
    }

    /// Several named queries, every one a write, in one transaction.
    public func batch(project: UUID, docs: URL, slug: String, steps: [(name: String, params: Any?)],
                      origin: String) async throws -> [String: Any] {
        let (folder, queries) = try Self.queries(docs: docs, slug: slug)
        let resolved = try steps.map { step -> (sql: String, params: Any?) in
            guard let query = queries[step.name] else { throw ArtifactError.noSuchQuery(step.name, known: queries.keys.sorted()) }
            guard query.write else { throw ArtifactError.badArgument("batch runs writes only; \(step.name) is not marked \"write\": true") }
            return (query.sql, step.params)
        }
        let out = try await on(project: project, slug: slug, artifact: folder) { db in
            ["results": try db.writeAll(resolved, maxRows: 1_000).map { $0.json(write: true) }]
        }
        changed(project: project, slug: slug, origin: origin)
        return out
    }

    /// Tables, views and indexes, the migrations, and the named queries.
    public func schema(project: UUID, docs: URL, slug: String) async throws -> [String: Any] {
        let folder = try ArtifactCatalog(docs: docs).existingFolder(of: slug)
        let queries = (try? ArtifactQueries.load(folder: folder)) ?? [:]
        let url = databaseURL(project: project, slug: slug)
        var out = try await on(project: project, slug: slug, artifact: folder) { db in
            var out = try db.schema()
            out["migrations"] = try db.migrationState(artifact: folder)
            return out
        }
        out["database"] = url.path
        out["queries"] = queries.values.sorted { $0.name < $1.name }.map { query -> [String: Any] in
            var row: [String: Any] = ["name": query.name, "sql": query.sql, "write": query.write]
            if !query.description.isEmpty { row["description"] = query.description }
            return row
        }
        return out
    }

    /// Applies the pending migrations now and says what ran.
    public func migrate(project: UUID, docs: URL, slug: String) async throws -> ArtifactMigrationReport {
        let folder = try ArtifactCatalog(docs: docs).existingFolder(of: slug)
        // `on` migrates before it runs the body; ask for a fresh pass to get its report.
        let report = try await on(project: project, slug: slug, artifact: folder, migrateFirst: false) { db in
            try db.migrate(artifact: folder)
        }
        if !report.applied.isEmpty { changed(project: project, slug: slug, origin: "agent") }
        return report
    }

    // MARK: - Plumbing

    private static func queries(docs: URL, slug: String) throws -> (URL, [String: ArtifactQuery]) {
        let folder = try ArtifactCatalog(docs: docs).existingFolder(of: slug)
        return (folder, try ArtifactQueries.load(folder: folder))
    }

    private func entry(project: UUID, slug: String) -> Entry {
        let key = "\(project.uuidString)/\(slug)"
        lock.lock(); defer { lock.unlock() }
        if let entry = entries[key] { return entry }
        let entry = Entry(label: "orchestrator.artifacts.\(slug)")
        entries[key] = entry
        return entry
    }

    private func on<T>(project: UUID, slug: String, artifact: URL, migrateFirst: Bool = true,
                       _ body: @escaping (ArtifactDatabase) throws -> T) async throws -> T {
        let entry = entry(project: project, slug: slug)
        let url = databaseURL(project: project, slug: slug)
        let box: Box<T> = try await withCheckedThrowingContinuation { continuation in
            entry.queue.async {
                do {
                    if entry.database == nil { entry.database = try ArtifactDatabase(url: url) }
                    guard let db = entry.database else { throw ArtifactError.sql("the database could not be opened") }
                    if migrateFirst { try db.migrate(artifact: artifact) }
                    continuation.resume(returning: Box(value: try body(db)))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        return box.value
    }

    private struct Box<T>: @unchecked Sendable { let value: T }

    private func changed(project: UUID, slug: String, origin: String) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChange, object: nil,
                                            userInfo: ["project": project, "slug": slug, "origin": origin])
        }
    }
}
