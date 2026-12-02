import Foundation
import OrchestratorCore
import OrchestratorShared

// `db_shape`: a database's shape from the planner's statistics, without
// reading a row: per table `reltuples`, per column `pg_stats` (null
// fraction, distinct count, most common values + frequencies, histogram
// bounds, correlation), per foreign key the fan-out. What the DB agent
// uses to write seed SQL that looks like prod.
//
// Values of prod data never leave as they are unless they are categories
// or numbers: most common values and histogram bounds of every column that
// isn't an enum, boolean or number (histograms also keep dates / times and
// intervals) come back as lengths and frequencies only.
extension DatabaseControlHandlers {
    static let maxCommonValues = 20
    static let maxHistogramBounds = 21

    @MainActor
    static func shape(_ req: Request, _ ctx: CommandContext, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) async throws -> AnyCodable? {
        let args = req.args ?? [:]
        let conn = try connection(args, ctx, store: store)
        let wanted = tableFilter(args["tables"])
        let run = try await readOnly(DatabaseShapeSQL.script(tables: wanted.map(\.table), schemas: conn.schemas), conn, store: store, rowLimit: nil)
        guard run.statements.count >= 3 else { throw CommandError("db_shape: unexpected answer from \(conn.name)") }
        let tables = DatabaseShape.build(tables: run.statements[0].rows, stats: run.statements[1].rows, foreignKeys: run.statements[2].rows,
                                         wanted: wanted)
        var out: [String: Any] = [
            "connection": conn.name,
            "environment": conn.environment.rawValue,
            "tables": tables,
            "count": tables.count,
            "masking": "most_common and histogram of columns that aren't enum / boolean / numeric (histograms: also date, time, interval) are given as {length, freq} / {count, min_length, max_length}: prod values never leave the database",
        ]
        let unanalyzed = tables.filter { ($0["columns"] as? [Any])?.isEmpty ?? true }.compactMap { $0["name"] as? String }
        if !unanalyzed.isEmpty {
            out["not_analyzed"] = unanalyzed
            out["note"] = "No statistics for \(unanalyzed.count) table(s): they were never ANALYZEd (or you can't read their columns). On prod, ask the operator to run ANALYZE; elsewhere db_execute can."
        }
        return AnyCodable(out)
    }

    /// `tables`: `["orders", "billing.invoices"]` or one comma-separated string.
    static func tableFilter(_ raw: AnyCodable?) -> [(schema: String?, table: String)] {
        var names: [String] = []
        if let list = raw?.value as? [Any] {
            names = list.compactMap { $0 as? String }
        } else if let s = raw?.string {
            names = s.split(separator: ",").map(String.init)
        }
        return names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { name in
            if let dot = name.firstIndex(of: ".") {
                return (String(name[..<dot]), String(name[name.index(after: dot)...]))
            }
            return (nil, name)
        }
    }
}

enum DatabaseShapeSQL {
    /// Three statements: tables, column statistics, foreign keys.
    static func script(tables: [String], schemas: [String]) -> String {
        let system = "n.nspname NOT IN ('pg_catalog', 'information_schema') AND n.nspname NOT LIKE 'pg\\_%'"
        let schemaFilter = schemas.isEmpty ? "" : " AND n.nspname IN (\(schemas.map(SQLLiteral.quote).joined(separator: ", ")))"
        let names = tables.map(SQLLiteral.quote).joined(separator: ", ")
        let tableFilter = tables.isEmpty ? "" : " AND c.relname IN (\(names))"
        return """
        SELECT n.nspname, c.relname, c.reltuples::bigint
        FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE c.relkind IN ('r', 'p', 'm') AND \(system)\(schemaFilter)\(tableFilter)
        ORDER BY 1, 2;
        SELECT n.nspname, c.relname, a.attname, format_type(a.atttypid, a.atttypmod), t.typtype::text, t.typcategory::text,
               s.null_frac, s.n_distinct, s.avg_width, s.most_common_vals::text, s.most_common_freqs::text,
               s.histogram_bounds::text, s.correlation
        FROM pg_stats s
        JOIN pg_namespace n ON n.nspname = s.schemaname
        JOIN pg_class c ON c.relnamespace = n.oid AND c.relname = s.tablename
        JOIN pg_attribute a ON a.attrelid = c.oid AND a.attname = s.attname
        JOIN pg_type t ON t.oid = a.atttypid
        WHERE NOT s.inherited AND \(system)\(schemaFilter)\(tableFilter)
        ORDER BY 1, 2, a.attnum;
        SELECT cn.nspname, cc.relname, pn.nspname, pc.relname, con.conname,
               (SELECT string_agg(a.attname, ',' ORDER BY k.ord)
                FROM unnest(con.conkey) WITH ORDINALITY k(attnum, ord)
                JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = k.attnum)
        FROM pg_constraint con
        JOIN pg_class cc ON cc.oid = con.conrelid JOIN pg_namespace cn ON cn.oid = cc.relnamespace
        JOIN pg_class pc ON pc.oid = con.confrelid JOIN pg_namespace pn ON pn.oid = pc.relnamespace
        WHERE con.contype = 'f'\(tables.isEmpty ? "" : " AND (cc.relname IN (\(names)) OR pc.relname IN (\(names)))")
        ORDER BY 1, 2, 5;
        """
    }
}

/// Turns the three result sets of `DatabaseShapeSQL` into the `db_shape`
/// answer (masking included). Pure, so it is tested without a server.
enum DatabaseShape {
    typealias Rows = [[String?]]

    static func build(tables: Rows, stats: Rows, foreignKeys: Rows, wanted: [(schema: String?, table: String)]) -> [[String: Any]] {
        func keep(_ schema: String, _ table: String) -> Bool {
            wanted.isEmpty || wanted.contains { $0.table == table && ($0.schema == nil || $0.schema == schema) }
        }
        var rows: [String: Double] = [:]
        var order: [String] = []
        var out: [String: [String: Any]] = [:]
        for r in tables {
            guard let schema = r[safe: 0] ?? nil, let name = r[safe: 1] ?? nil, keep(schema, name) else { continue }
            let key = "\(schema).\(name)"
            let tuples = (r[safe: 2] ?? nil).flatMap(Double.init) ?? -1
            rows[key] = tuples
            order.append(key)
            var t: [String: Any] = ["schema": schema, "name": name, "columns": [[String: Any]]()]
            t["rows"] = tuples >= 0 ? Int64(tuples) as Any : NSNull()
            if tuples < 0 { t["rows_note"] = "never analyzed" }
            out[key] = t
        }

        // Column stats, kept for the FK fan-out too.
        var columnStats: [String: (nullFrac: Double, distinct: Double?)] = [:]
        for r in stats {
            guard let schema = r[safe: 0] ?? nil, let table = r[safe: 1] ?? nil, let column = r[safe: 2] ?? nil else { continue }
            let key = "\(schema).\(table)"
            guard out[key] != nil else { continue }
            let col = columnDict(r)
            var cols = out[key]?["columns"] as? [[String: Any]] ?? []
            cols.append(col)
            out[key]?["columns"] = cols
            let nullFrac = (r[safe: 6] ?? nil).flatMap(Double.init) ?? 0
            let nd = (r[safe: 7] ?? nil).flatMap(Double.init)
            let distinct = nd.map { $0 >= 0 ? $0 : -$0 * max(rows[key] ?? 0, 0) }
            columnStats["\(key).\(column)"] = (nullFrac, distinct)
        }

        for r in foreignKeys {
            guard let cs = r[safe: 0] ?? nil, let ct = r[safe: 1] ?? nil, let ps = r[safe: 2] ?? nil, let pt = r[safe: 3] ?? nil,
                  let name = r[safe: 4] ?? nil else { continue }
            let columns = ((r[safe: 5] ?? nil) ?? "").split(separator: ",").map(String.init)
            let childKey = "\(cs).\(ct)"
            var fk: [String: Any] = ["name": name, "columns": columns, "references": "\(ps).\(pt)"]
            if columns.count == 1, let childRows = rows[childKey], childRows > 0,
               let stat = columnStats["\(childKey).\(columns[0])"], let distinct = stat.distinct, distinct > 0 {
                let withValue = childRows * (1 - stat.nullFrac)
                fk["avg_children_per_parent"] = (withValue / distinct * 100).rounded() / 100
                fk["parents_with_children"] = Int64(distinct.rounded())
                if let parentRows = rows["\(ps).\(pt)"], parentRows > 0 {
                    fk["share_of_parents_with_children"] = (min(distinct / parentRows, 1) * 1000).rounded() / 1000
                }
                fk["null_frac"] = stat.nullFrac
            }
            if out[childKey] != nil {
                var list = out[childKey]?["foreign_keys"] as? [[String: Any]] ?? []
                list.append(fk)
                out[childKey]?["foreign_keys"] = list
            }
        }
        return order.compactMap { out[$0] }
    }

    /// One `pg_stats` row → the column's entry, masked where it must be.
    static func columnDict(_ r: [String?]) -> [String: Any] {
        let typtype = (r[safe: 4] ?? nil) ?? ""
        let category = (r[safe: 5] ?? nil) ?? ""
        let showValues = typtype == "e" || category == "B" || category == "N"
        let showHistogram = showValues || category == "D" || category == "T"
        var d: [String: Any] = ["name": (r[safe: 2] ?? nil) ?? "", "type": (r[safe: 3] ?? nil) ?? ""]
        if let v = (r[safe: 6] ?? nil).flatMap(Double.init) { d["null_frac"] = v }
        if let v = (r[safe: 7] ?? nil).flatMap(Double.init) {
            d["n_distinct"] = v
            if v < 0 { d["n_distinct_note"] = "negative = a fraction of the rows (−1: every row distinct)" }
        }
        if let v = (r[safe: 8] ?? nil).flatMap(Int.init) { d["avg_width"] = v }
        if let v = (r[safe: 12] ?? nil).flatMap(Double.init) { d["correlation"] = v }

        let values = (r[safe: 9] ?? nil).map(PGArrayText.parse) ?? []
        let freqs = ((r[safe: 10] ?? nil).map(PGArrayText.parse) ?? []).map { $0.flatMap(Double.init) }
        if !values.isEmpty {
            d["most_common"] = zip(values, freqs).prefix(DatabaseControlHandlers.maxCommonValues).map { value, freq -> [String: Any] in
                var e: [String: Any] = [:]
                if showValues {
                    e["value"] = value.map { $0 as Any } ?? NSNull()
                } else {
                    e["length"] = value.map { $0.count as Any } ?? NSNull()
                }
                if let freq { e["freq"] = freq }
                return e
            }
            if !showValues { d["most_common_masked"] = true }
        }
        let bounds = (r[safe: 11] ?? nil).map(PGArrayText.parse) ?? []
        if !bounds.isEmpty {
            if showHistogram {
                d["histogram"] = sample(bounds, max: DatabaseControlHandlers.maxHistogramBounds).map { $0.map { $0 as Any } ?? NSNull() }
            } else {
                let lengths = bounds.compactMap { $0?.count }
                d["histogram"] = ["count": bounds.count, "min_length": lengths.min() ?? 0, "max_length": lengths.max() ?? 0, "masked": true] as [String: Any]
            }
        }
        return d
    }

    /// At most `max` evenly spaced elements, first and last kept.
    static func sample<T>(_ list: [T], max: Int) -> [T] {
        guard list.count > max, max > 1 else { return list }
        return (0..<max).map { list[Int((Double($0) * Double(list.count - 1) / Double(max - 1)).rounded())] }
    }
}

/// Postgres's text form of a one-dimensional array (`{a,"b c",NULL}`):
/// quoted elements with backslash escapes, unquoted `NULL` = nil. A nested
/// element (`{1,2}` inside) is kept as its text.
enum PGArrayText {
    static func parse(_ text: String) -> [String?] {
        let chars = Array(text.trimmingCharacters(in: .whitespaces))
        guard chars.first == "{", chars.last == "}" else { return [] }
        var out: [String?] = []
        var i = 1
        let end = chars.count - 1
        while i < end {
            var element = ""
            var quoted = false
            if chars[i] == "\"" {
                quoted = true
                i += 1
                while i < end, chars[i] != "\"" {
                    if chars[i] == "\\", i + 1 < end { i += 1 }
                    element.append(chars[i])
                    i += 1
                }
                i += 1
            } else if chars[i] == "{" {
                var depth = 0
                repeat {
                    if chars[i] == "{" { depth += 1 }
                    if chars[i] == "}" { depth -= 1 }
                    element.append(chars[i])
                    i += 1
                } while i < end && depth > 0
            } else {
                while i < end, chars[i] != "," {
                    element.append(chars[i])
                    i += 1
                }
            }
            out.append(!quoted && element == "NULL" ? nil : element)
            while i < end, chars[i] != "," { i += 1 }
            i += 1
        }
        return out
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
