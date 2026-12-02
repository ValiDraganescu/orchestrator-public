import Foundation

/// The text of a saved query file: a `-- @key value` comment header, then
/// the SQL.
///
///     -- @name Customer invoices
///     -- @folder Support
///     -- @description Open invoices of one customer, newest first.
///     -- @connection Prod
///     -- @param customer_id uuid
///     -- @author agent DB agent (billing)
///     -- @updated 2026-10-23T18:05:55Z
///
///     SELECT … WHERE customer_id = :customer_id
///
/// Files are edited by hand too, so `parse` is tolerant: keys in any case
/// and order, unknown keys ignored, repeated `@description` lines joined,
/// a missing `@name` / `@folder` taken from the path, a file without a
/// header is all SQL. The parameters are always the SQL's own
/// (`SQLScript.parameters`); `@param` lines only carry their types.
public enum SavedQueryFile {
    /// The header ends at the first line that isn't a `-- @key` comment.
    public static func parse(_ text: String, id: String) -> SavedQuery {
        var name: String?
        var folder: String?
        var descriptionLines: [String] = []
        var connection: String?
        var types: [String: String] = [:]
        var author: QueryAuthor = .user
        var updated: Date?

        var lines = text.components(separatedBy: "\n")
        var consumed = 0
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("--") else { break }
            let body = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            guard body.hasPrefix("@") else { break }
            consumed += 1
            let parts = body.dropFirst().split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard let key = parts.first?.lowercased() else { continue }
            let value = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            switch key {
            case "name": name = value.isEmpty ? nil : value
            case "folder": folder = value.isEmpty ? nil : value
            case "description": descriptionLines.append(value)
            case "connection": connection = value.isEmpty ? nil : value
            case "param":
                let p = value.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                if let n = p.first {
                    let pname = n.hasPrefix(":") || n.hasPrefix("$") ? String(n.dropFirst()) : String(n)
                    if p.count > 1 { types[pname] = p[1].trimmingCharacters(in: .whitespaces) }
                }
            case "author": author = parseAuthor(value)
            case "updated": updated = ISO8601DateFormatter().date(from: value)
            default: break
            }
        }
        lines.removeFirst(consumed)
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
        let sql = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

        let pathParts = id.split(separator: "/").map(String.init)
        let description = descriptionLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return SavedQuery(
            id: id,
            name: name ?? SavedQueryPaths.title(fromSlug: pathParts.last ?? id),
            folder: folder ?? (pathParts.count > 1 ? SavedQueryPaths.title(fromSlug: pathParts.dropLast().joined(separator: "/")) : nil),
            description: description.isEmpty ? nil : description,
            connectionName: connection,
            sql: sql,
            parameters: SQLScript.parameters(sql).map { QueryParameter(name: $0, type: types[$0]) },
            author: author,
            updatedAt: updated ?? Date(timeIntervalSince1970: 0)
        )
    }

    public static func render(_ query: SavedQuery) -> String {
        var header = ["-- @name \(oneLine(query.name))"]
        if let folder = query.folder, !folder.isEmpty { header.append("-- @folder \(oneLine(folder))") }
        if let description = query.description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
            for line in description.components(separatedBy: .newlines) { header.append("-- @description \(line)") }
        }
        if let connection = query.connectionName, !connection.isEmpty { header.append("-- @connection \(oneLine(connection))") }
        for p in query.parameters {
            header.append(p.type.map { "-- @param \(p.name) \(oneLine($0))" } ?? "-- @param \(p.name)")
        }
        header.append("-- @author \(renderAuthor(query.author))")
        header.append("-- @updated \(ISO8601DateFormatter().string(from: query.updatedAt))")
        return header.joined(separator: "\n") + "\n\n" + query.sql.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    /// `you`, or `agent <name>` with ` (<project>)` when it ran elsewhere.
    static func renderAuthor(_ author: QueryAuthor) -> String {
        switch author {
        case .user: return "you"
        case .agent(let name, let project):
            if let project, !project.isEmpty { return "agent \(oneLine(name)) (\(oneLine(project)))" }
            return "agent \(oneLine(name))"
        }
    }

    /// Accepts `agent <name> (<project>)` and `agent <name> [<project>]`.
    static func parseAuthor(_ value: String) -> QueryAuthor {
        let v = value.trimmingCharacters(in: .whitespaces)
        guard v.lowercased().hasPrefix("agent") else { return .user }
        var rest = v.dropFirst("agent".count).trimmingCharacters(in: .whitespaces)
        var project: String?
        for (open, close) in [("(", ")"), ("[", "]")] where rest.hasSuffix(close) {
            if let r = rest.range(of: " " + open, options: .backwards) {
                project = String(rest[r.upperBound...].dropLast()).trimmingCharacters(in: .whitespaces)
                rest = String(rest[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        return .agent(name: rest.isEmpty ? "agent" : rest, project: project?.isEmpty == true ? nil : project)
    }

    private static func oneLine(_ s: String) -> String {
        s.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}

/// Where saved query files live: `<projectRoot>/.orchestrator/queries/`,
/// one `<folder-slug>/<name-slug>.sql` per query; the id is that path
/// without `.sql`.
public enum SavedQueryPaths {
    public static func directory(projectRoot: String) -> URL {
        URL(fileURLWithPath: projectRoot).appendingPathComponent(".orchestrator/queries", isDirectory: true)
    }

    public static func fileURL(projectRoot: String, id: String) -> URL {
        directory(projectRoot: projectRoot).appendingPathComponent(id + ".sql")
    }

    /// `Support` + `Customer invoices` → `support/customer-invoices`.
    public static func id(folder: String?, name: String) -> String {
        let file = slug(name).isEmpty ? "query" : slug(name)
        let dirs = (folder ?? "").split(separator: "/").map { slug(String($0)) }.filter { !$0.isEmpty }
        return (dirs + [file]).joined(separator: "/")
    }

    /// Lower-case ASCII letters and digits, runs of anything else as one `-`.
    public static func slug(_ text: String) -> String {
        var out = ""
        var dash = false
        for ch in text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased() {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                if dash && !out.isEmpty { out.append("-") }
                out.append(ch)
                dash = false
            } else {
                dash = true
            }
        }
        return out
    }

    /// `customer-invoices` → `Customer invoices` (a file without `@name`).
    static func title(fromSlug slug: String) -> String {
        let words = slug.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// Every `.sql` file under the directory, parsed, sorted by folder then
    /// name. Unreadable files are skipped.
    public static func load(projectRoot: String) -> [SavedQuery] {
        let dir = directory(projectRoot: projectRoot).standardizedFileURL
        guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey],
                                                          options: [.skipsHiddenFiles]) else { return [] }
        var out: [SavedQuery] = []
        let prefix = dir.path.hasSuffix("/") ? dir.path : dir.path + "/"
        for case let url as URL in walker where url.pathExtension.lowercased() == "sql" {
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix), let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let id = String(path.dropFirst(prefix.count).dropLast(4))
            var query = SavedQueryFile.parse(text, id: id)
            if query.updatedAt.timeIntervalSince1970 == 0,
               let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                query.updatedAt = modified
            }
            out.append(query)
        }
        return out.sorted {
            let fa = $0.folder ?? "", fb = $1.folder ?? ""
            if fa != fb { return fa.localizedCaseInsensitiveCompare(fb) == .orderedAscending }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}
