import Foundation

/// One named query of an artifact's `queries.json`.
public struct ArtifactQuery: Equatable, Sendable {
    public let name: String
    public let sql: String
    /// Writes run on the database's writing connection, in a transaction; the others on the
    /// read-only one, so a query not marked `write` can never change the data.
    public let write: Bool
    public let description: String
}

/// `queries.json`: `{ "name": { "sql": "…", "write": true, "description": "…" } }`, or
/// `{ "name": "SELECT …" }` for a read. Read fresh on every call (it is a small file), so an
/// agent's edit is live at once.
public enum ArtifactQueries {
    public static func load(folder: URL) throws -> [String: ArtifactQuery] {
        let file = folder.appendingPathComponent(ArtifactCatalog.queriesFile)
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let data: Data
        do { data = try Data(contentsOf: file) } catch { throw ArtifactError.badQueries(error.localizedDescription) }
        guard !data.isEmpty else { return [:] }
        let parsed: Any
        do { parsed = try JSONSerialization.jsonObject(with: data) } catch {
            throw ArtifactError.badQueries("not JSON (\(error.localizedDescription))")
        }
        guard let object = parsed as? [String: Any] else { throw ArtifactError.badQueries("the top level must be an object of named queries") }
        var out: [String: ArtifactQuery] = [:]
        for (name, value) in object {
            if let sql = value as? String {
                out[name] = ArtifactQuery(name: name, sql: sql, write: false, description: "")
            } else if let entry = value as? [String: Any], let sql = entry["sql"] as? String {
                out[name] = ArtifactQuery(name: name, sql: sql, write: (entry["write"] as? Bool) ?? false,
                                          description: entry["description"] as? String ?? "")
            } else {
                throw ArtifactError.badQueries("\(name) must be a string of SQL or an object with `sql`")
            }
        }
        return out
    }
}
