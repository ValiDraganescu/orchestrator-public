import Foundation

/// A query shape's plan, as far as the analyzers care: its sequential
/// scans. Shapes with `$n` parameters get a generic plan
/// (`EXPLAIN (GENERIC_PLAN)`, PG16+); the others a plain `EXPLAIN`. Never
/// `ANALYZE`: nothing runs, and the read-only transaction refuses writes
/// anyway (an EXPLAIN-only UPDATE is allowed there because it never
/// executes).
public struct QueryPlan: Codable, Hashable, Sendable {
    public struct SeqScan: Codable, Hashable, Sendable {
        public var schema: String?
        public var table: String
        public var alias: String?
        /// The node's `Filter`, as the planner prints it.
        public var filter: String?
        /// Columns of the table the filter reads, in order of appearance.
        public var filterColumns: [String]
        public var estimatedRows: Double?

        public init(schema: String?, table: String, alias: String?, filter: String?, filterColumns: [String], estimatedRows: Double?) {
            self.schema = schema
            self.table = table
            self.alias = alias
            self.filter = filter
            self.filterColumns = filterColumns
            self.estimatedRows = estimatedRows
        }
    }

    public var generic: Bool
    public var seqScans: [SeqScan]

    public init(generic: Bool, seqScans: [SeqScan]) {
        self.generic = generic
        self.seqScans = seqScans
    }
}

enum PlanReader {
    /// The EXPLAIN script for a shape's text, or nil when it can't be
    /// explained here: hidden text, cut text, not a plannable statement,
    /// or `$n` parameters on a server older than 16.
    static func explainSQL(for query: String, profile: ServerProfile) -> (sql: String, generic: Bool)? {
        let text = explainable(query)
        guard !text.isEmpty, text != "<insufficient privilege>", text.count < ReadingQueries.queryTextLimit,
              SQLScript.split(text).count == 1 else { return nil }
        let first = text.prefix(12).lowercased()
        guard ["select", "with", "update", "delete", "insert", "values", "table"].contains(where: { first.hasPrefix($0) }) else { return nil }
        let generic = !SQLScript.parameters(text).isEmpty
        if generic, !profile.hasGenericPlans { return nil }
        let options = generic ? "GENERIC_PLAN, VERBOSE, FORMAT JSON" : "VERBOSE, FORMAT JSON"
        return ("SET LOCAL statement_timeout = '5s';\nEXPLAIN (\(options)) \(text)", generic)
    }

    /// A shape's text made valid SQL again: pg_stat_statements replaces
    /// the string of a typed literal (`interval '1 day'`) with `$n`, which
    /// leaves `interval $1`; that becomes `$1::interval`.
    static func explainable(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\b(interval|timestamptz|timestamp|date|timetz|time|numeric|decimal|text|varchar|jsonb|json|uuid|inet|cidr|boolean|bool|bytea|money|bigint|smallint|integer|int|real)\s+(\$\d+)"#,
                                  with: "$2::$1", options: [.regularExpression, .caseInsensitive])
    }

    /// Parses `EXPLAIN (FORMAT JSON)` output (one row, one JSON value).
    static func parse(json: String, generic: Bool) -> QueryPlan? {
        guard let data = json.data(using: .utf8),
              let top = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let root = top.first?["Plan"] as? [String: Any] else { return nil }
        var scans: [QueryPlan.SeqScan] = []
        walk(root, into: &scans)
        return QueryPlan(generic: generic, seqScans: scans)
    }

    private static func walk(_ node: [String: Any], into scans: inout [QueryPlan.SeqScan]) {
        if (node["Node Type"] as? String) == "Seq Scan", let table = node["Relation Name"] as? String {
            let alias = node["Alias"] as? String
            let filter = node["Filter"] as? String
            scans.append(QueryPlan.SeqScan(
                schema: node["Schema"] as? String, table: table, alias: alias, filter: filter,
                filterColumns: filter.map { filterColumns($0, qualifiers: [alias, table].compactMap { $0 }) } ?? [],
                estimatedRows: node["Plan Rows"] as? Double ?? (node["Plan Rows"] as? Int).map(Double.init)))
        }
        for child in node["Plans"] as? [[String: Any]] ?? [] { walk(child, into: &scans) }
    }

    /// The columns a filter reads of one relation: `alias.column` (VERBOSE
    /// qualifies every column), string literals and `::casts` left out.
    static func filterColumns(_ filter: String, qualifiers: [String]) -> [String] {
        let stripped = filter.replacingOccurrences(of: "'(?:[^']|'')*'", with: "''", options: .regularExpression)
        guard let re = try? NSRegularExpression(pattern: #"("?[A-Za-z_][\w$]*"?)\.("?[A-Za-z_][\w$]*"?)"#) else { return [] }
        var out: [String] = []
        let ns = stripped as NSString
        for m in re.matches(in: stripped, range: NSRange(location: 0, length: ns.length)) {
            let q = CatalogSnapshot.unquote(ns.substring(with: m.range(at: 1)))
            let c = CatalogSnapshot.unquote(ns.substring(with: m.range(at: 2)))
            guard qualifiers.contains(where: { $0.lowercased() == q.lowercased() }), !out.contains(c) else { continue }
            out.append(c)
        }
        return out
    }
}
