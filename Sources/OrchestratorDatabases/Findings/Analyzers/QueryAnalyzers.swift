import Foundation

/// Findings about query shapes, from a capture's window.
///
/// - `queries/seq-scan/<schema.table>/<filter columns>`: shapes whose plan
///   reads a big table (≥ 10k rows) sequentially. Shapes scanning the same
///   table on the same columns are one finding. Severity by share of
///   database time: ≥ 20% high, ≥ 5% medium, else low (kept when ≥ 1% or
///   ≥ 1,000 calls/day).
/// - `queries/hot/<queryid>`: a shape taking ≥ 25% of database time that
///   no seq-scan finding covers. ≥ 50% medium, else low.
/// - `queries/function-wrapped/<schema.table>/<fn>(<column>)`: a WHERE
///   comparing `fn(column)` with no index on that expression. Medium at
///   ≥ 5% of time or ≥ 10k calls/day, else low (kept at ≥ 100 calls/day).
/// - `queries/leading-wildcard/<schema.table>/<column>`: `LIKE '%…'`, or a
///   pattern built by concatenation (`$1 || $2`, how pg_stat_statements
///   shows `'%' || term || '%'`), with no trigram index on the column.
///   Medium at ≥ 5% of time on a big table, else low.
enum QueryAnalyzers {
    static func findings(_ input: FindingsInput) -> [DatabaseFinding] {
        guard let window = input.window else { return [] }
        var out: [DatabaseFinding] = []
        let (scans, covered) = seqScans(input, window)
        out += scans
        out += hot(input, window, covered: covered)
        out += functionWrapped(input, window)
        out += leadingWildcard(input, window)
        return out
    }

    // MARK: - Sequential scans of big tables

    private struct ScanGroup {
        var schema: String
        var table: String
        var columns: [String]
        var shapes: [CaptureWindow.Statement] = []
        var generic = false
        var rows: Int64
    }

    private static func seqScans(_ input: FindingsInput, _ window: CaptureWindow) -> ([DatabaseFinding], Set<Int64>) {
        var groups: [String: ScanGroup] = [:]
        var order: [String] = []
        for s in window.statements {
            guard let plan = input.plans[s.queryID] else { continue }
            var seenInShape = Set<String>()
            for scan in plan.seqScans {
                guard let (schema, table) = resolve(scan, input),
                      let rows = input.table(schema, table)?.liveTuples, rows >= FindingsAnalysis.bigTableRows else { continue }
                let cols = scan.filterColumns.sorted()
                let key = "\(schema).\(table)/\(cols.joined(separator: "+"))"
                guard seenInShape.insert(key).inserted else { continue }
                if groups[key] == nil {
                    groups[key] = ScanGroup(schema: schema, table: table, columns: scan.filterColumns, rows: rows)
                    order.append(key)
                }
                groups[key]?.shapes.append(s)
                if plan.generic { groups[key]?.generic = true }
            }
        }

        var findings: [DatabaseFinding] = []
        var covered = Set<Int64>()
        for key in order {
            guard let g = groups[key] else { continue }
            let calls = g.shapes.reduce(Int64(0)) { $0 + $1.calls }
            let time = g.shapes.reduce(0.0) { $0 + $1.totalTimeMs }
            let share = window.totalTimeMs > 0 ? time / window.totalTimeMs : 0
            let perDay = window.perDay(calls)
            guard share >= 0.01 || perDay >= 1_000 else { continue }
            covered.formUnion(g.shapes.map(\.queryID))
            let severity: FindingSeverity = share >= 0.2 ? .high : share >= 0.05 ? .medium : .low
            let mean = calls > 0 ? time / Double(calls) : 0
            let qualified = FindingText.qualified(g.schema, g.table)
            let leading = g.columns.compactMap { col in
                input.catalog?.indexes(on: g.schema, g.table).first { $0.isValid && $0.columns.first == col }
            }.first

            let who = g.shapes.count == 1 ? "One statement accounts" : "\(g.shapes.count) statement shapes account"
            var evidence = "\(who) for \(FindingText.percent(share)) of all database time in the window "
                + "(\(FindingText.count(calls)) calls, \(FindingText.milliseconds(mean)) mean). "
            evidence += g.shapes.count == 1 ? "Its plan" : "Their plans"
            evidence += " read all of \(qualified) (\(FindingText.compact(g.rows)) rows) with a sequential scan"
            evidence += g.columns.isEmpty ? " and no filter." : ", filtering on \(g.columns.joined(separator: ", "))."
            if g.generic { evidence += " (Generic plan: the planner's choice without the parameter values.)" }
            var direction: String
            if let first = g.columns.first {
                if let leading, input.catalog != nil {
                    evidence += " An index led by \(first) exists (\(leading.name)), but the planner does not use it here."
                    direction = "Compare the plan with the values the code really sends (EXPLAIN with those values) and look at how many rows "
                        + "the filter keeps: the planner skips \(leading.name) when it expects most of the table, or when the column is "
                        + "wrapped in an expression or cast."
                } else {
                    if input.catalog != nil {
                        evidence += " No index on \(qualified) has \(first) as its leading column."
                    }
                    direction = "An index on \(qualified) led by \(first) is the likely candidate. Check the calling code too: whether it "
                        + "needs every row it reads, and how often it runs (\(FindingText.count(Int64(perDay.rounded()))) calls/day)."
                }
            } else {
                direction = "The statement reads the whole table on every call. Look at the calling code: whether it needs every row, "
                    + "or is missing a WHERE or LIMIT."
            }
            let top = g.shapes[0]
            let id = "queries/seq-scan/\(qualified)" + (g.columns.isEmpty ? "" : "/" + g.columns.sorted().joined(separator: "+"))
            let summary = input.querySummary("\(input.querySource) · \(FindingText.count(Int64(perDay.rounded()))) calls/day · "
                + "\(FindingText.duration(ms: mean)) mean")
            findings.append(input.finding(
                id, severity, .queries,
                title: (severity == .low ? "Query reads all of " : "Hot query reads all of ") + qualified,
                summary: summary,
                stats: [.init("Calls / day", FindingText.count(Int64(perDay.rounded()))),
                        .init("Mean time", FindingText.milliseconds(mean)),
                        .init("Share of DB time", FindingText.percent(share)),
                        .init("Table rows", FindingText.compact(g.rows))],
                evidence: evidence, direction: direction,
                checkSQL: checkSQL(input, shapes: g.shapes, explain: top, generic: g.generic)))
        }
        return (findings, covered)
    }

    private static func resolve(_ scan: QueryPlan.SeqScan, _ input: FindingsInput) -> (String, String)? {
        if let schema = scan.schema { return (schema, scan.table) }
        if let t = input.catalog?.resolveTable(scan.table) { return (t.schema, t.name) }
        let matches = input.tables.filter { $0.name == scan.table }
        guard let t = matches.first(where: { $0.schema == "public" }) ?? matches.first else { return nil }
        return (t.schema, t.name)
    }

    /// The stats row of the shapes (statements mode) and the EXPLAIN of
    /// the hottest one (generic when it has parameters).
    private static func checkSQL(_ input: FindingsInput, shapes: [CaptureWindow.Statement], explain: CaptureWindow.Statement?,
                                 generic: Bool) -> String {
        var parts: [String] = []
        if input.mode != .sampling, !shapes.isEmpty {
            let ids = shapes.prefix(5).map { String($0.queryID) }
            let filter = ids.count == 1 ? "queryid = \(ids[0])" : "queryid IN (\(ids.joined(separator: ", ")))"
            parts.append("SELECT calls, \(input.meanColumn), query\n  FROM pg_stat_statements\n WHERE \(filter);")
        }
        if let explain, !explain.query.isEmpty, explain.query != "<insufficient privilege>" {
            let text = PlanReader.explainable(explain.query)
            parts.append((generic ? "EXPLAIN (GENERIC_PLAN)\n" : "EXPLAIN\n") + text + ";")
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Hot shapes

    private static func hot(_ input: FindingsInput, _ window: CaptureWindow, covered: Set<Int64>) -> [DatabaseFinding] {
        window.statements.compactMap { s in
            let share = window.share(s)
            guard share >= 0.25, !covered.contains(s.queryID) else { return nil }
            let perDay = Int64(window.perDay(s.calls).rounded())
            let rowsPerCall = s.calls > 0 ? Double(s.rows) / Double(s.calls) : 0
            var evidence = "One statement shape accounts for \(FindingText.percent(share)) of all database time in the window: "
                + "\(FindingText.count(s.calls)) calls, \(FindingText.milliseconds(s.meanMs)) mean, "
                + "\(FindingText.count(Int64(rowsPerCall.rounded()))) rows per call."
            let blocks = s.blocksHit + s.blocksRead
            if blocks > 0, s.blocksRead > 0 {
                evidence += " \(FindingText.percent(Double(s.blocksRead) / Double(blocks))) of the blocks it touched came from disk."
            }
            if let plan = input.plans[s.queryID], plan.seqScans.isEmpty {
                evidence += " Its plan reads no table sequentially."
            }
            let generic = input.plans[s.queryID]?.generic ?? !SQLScript.parameters(s.query).isEmpty
            return input.finding(
                "queries/hot/\(s.queryID)", share >= 0.5 ? .medium : .low, .queries,
                title: "One query shape takes \(FindingText.percent(share)) of database time",
                summary: input.querySummary("\(input.querySource) · \(FindingText.count(perDay)) calls/day · \(FindingText.duration(ms: s.meanMs)) mean"),
                stats: [.init("Calls / day", FindingText.count(perDay)),
                        .init("Mean time", FindingText.milliseconds(s.meanMs)),
                        .init("Share of DB time", FindingText.percent(share)),
                        .init("Rows / call", FindingText.count(Int64(rowsPerCall.rounded())))],
                evidence: evidence,
                direction: "Start with the calling code: how often it runs (\(FindingText.count(perDay)) calls/day), whether the results "
                    + "could be reused, and whether it needs every row it returns. Then its plan with the values the code really sends.",
                checkSQL: checkSQL(input, shapes: [s], explain: s, generic: generic))
        }
    }

    // MARK: - Function-wrapped columns

    private struct WrappedGroup {
        var schema: String
        var table: String
        var column: String
        var function: String
        var example: String
        var shapes: [CaptureWindow.Statement] = []
    }

    static let wrappedPattern = try! NSRegularExpression(
        pattern: #"\b(lower|upper|date|date_trunc|trim|btrim|ltrim|rtrim|coalesce|to_char|abs|md5)\s*\(\s*(?:(?:\$\d+|'[^']*')\s*,\s*)?((?:"?[A-Za-z_]\w*"?\.)?"?[A-Za-z_]\w*"?)(?:\s*::\s*[A-Za-z_][\w ]*?)?\s*(?:,\s*[^()]*)?\)\s*(=|<>|!=|<=|>=|<|>|\bIN\b|\bNOT\s+IN\b|\bLIKE\b|\bILIKE\b|\bBETWEEN\b)"#,
        options: [.caseInsensitive])

    private static func functionWrapped(_ input: FindingsInput, _ window: CaptureWindow) -> [DatabaseFinding] {
        guard let catalog = input.catalog else { return [] }
        var groups: [String: WrappedGroup] = [:]
        var order: [String] = []
        for s in window.statements {
            guard let whereRange = s.query.range(of: #"\bwhere\b"#, options: [.regularExpression, .caseInsensitive]) else { continue }
            let tail = String(s.query[whereRange.lowerBound...])
            let aliases = tableAliases(s.query, catalog: catalog)
            let ns = tail as NSString
            var seenInShape = Set<String>()
            for m in wrappedPattern.matches(in: tail, range: NSRange(location: 0, length: ns.length)) {
                let fn = ns.substring(with: m.range(at: 1)).lowercased()
                let token = ns.substring(with: m.range(at: 2))
                guard let (table, column) = resolveColumn(token, aliases: aliases, catalog: catalog),
                      (input.table(table.schema, table.name)?.liveTuples ?? 0) >= FindingsAnalysis.smallTableRows,
                      !hasExpressionIndex(catalog.indexes(on: table.schema, table.name), function: fn, column: column) else { continue }
                let key = "\(table.schema).\(table.name)/\(fn)(\(column))"
                guard seenInShape.insert(key).inserted else { continue }
                if groups[key] == nil {
                    let example = ns.substring(with: m.range).trimmingCharacters(in: .whitespaces)
                    groups[key] = WrappedGroup(schema: table.schema, table: table.name, column: column, function: fn, example: example)
                    order.append(key)
                }
                groups[key]?.shapes.append(s)
            }
        }
        return order.compactMap { key in
            guard let g = groups[key] else { return nil }
            let calls = g.shapes.reduce(Int64(0)) { $0 + $1.calls }
            let time = g.shapes.reduce(0.0) { $0 + $1.totalTimeMs }
            let share = window.totalTimeMs > 0 ? time / window.totalTimeMs : 0
            let perDay = window.perDay(calls)
            guard perDay >= 100 || share >= 0.01 else { return nil }
            let mean = calls > 0 ? time / Double(calls) : 0
            let qualified = FindingText.qualified(g.schema, g.table)
            let plain = catalog.indexes(on: g.schema, g.table).first { $0.isValid && $0.columns.first == g.column }
            let seqScan = g.shapes.contains { s in input.plans[s.queryID]?.seqScans.contains { $0.table == g.table } ?? false }
            let planned = g.shapes.contains { input.plans[$0.queryID] != nil }
            let expr = "\(g.function)(\(g.column))"
            var evidence = "The statement filters on \(g.example) \(g.shapes.count > 1 ? "(and \(g.shapes.count - 1) more shapes like it)" : "")"
                .trimmingCharacters(in: .whitespaces) + ". "
            if let plain {
                evidence += "The only index led by \(g.table).\(g.column) is a plain \(plain.method) (\(plain.name)), so the planner cannot use it for \(expr)"
            } else {
                evidence += "No index on \(qualified) covers \(g.column) or \(expr), so the planner cannot use an index for it"
            }
            evidence += seqScan ? " and scans the table." : "."
            var direction = "An expression index on \(expr) would let the planner use an index"
            switch g.function {
            case "lower", "upper":
                direction += "; so would storing the value already normalized (a citext column compares case-insensitively)."
            case "date", "date_trunc", "to_char":
                direction += "; so would a range condition on the bare column (\(g.column) >= $1 AND \(g.column) < $2), which a plain index on it serves."
            default:
                direction += ", or a condition on the bare column."
            }
            direction += " Check the calling code for which form it sends."
            let check = (input.mode == .sampling ? "" : "SELECT query, calls, \(input.meanColumn)\n  FROM pg_stat_statements\n WHERE query ILIKE \(FindingText.literal("%\(g.function)(%\(g.column)%"));\n\n")
                + "SELECT indexrelid::regclass, pg_get_indexdef(indexrelid)\n  FROM pg_index\n WHERE indrelid = \(FindingText.literal(qualified))::regclass;"
            return input.finding(
                "queries/function-wrapped/\(qualified)/\(expr)",
                share >= 0.05 || perDay >= 10_000 ? .medium : .low, .queries,
                title: "\(g.table) looked up by \(expr), no matching index",
                summary: input.querySummary("\(input.querySource) · \(FindingText.count(Int64(perDay.rounded()))) calls/day · \(FindingText.duration(ms: mean)) mean"),
                stats: [.init("Calls / day", FindingText.compact(Int64(perDay.rounded()))),
                        .init("Mean time", FindingText.milliseconds(mean)),
                        .init("Index on \(g.column)", plain == nil ? "none" : "plain"),
                        .init("Plan", seqScan ? "Seq Scan" : planned ? "no seq scan" : "not read")],
                evidence: evidence, direction: direction, checkSQL: check)
        }
    }

    static func hasExpressionIndex(_ indexes: [CatalogSnapshot.Index], function: String, column: String) -> Bool {
        indexes.contains { index in
            guard index.isValid, index.columns.contains(where: { $0 == nil }) else { return false }
            let def = normalizedDefinition(index.definition)
            guard let r = def.range(of: function + "(") else { return false }
            return def[r.upperBound...].contains(column.lowercased())
        }
    }

    /// Lowercased, without spaces, quotes or casts: `lower((email)::text)`
    /// → `lower((email))`.
    static func normalizedDefinition(_ def: String) -> String {
        def.lowercased()
            .replacingOccurrences(of: #"::[a-z_ ]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "((", with: "(")
    }

    // MARK: - Leading wildcards

    static let wildcardPattern = try! NSRegularExpression(
        pattern: #"((?:"?[A-Za-z_]\w*"?\.)?"?[A-Za-z_]\w*"?)(?:\s*::\s*[A-Za-z_]\w*)?\s+(?:NOT\s+)?(I?LIKE)\s+('%|\$\d+\s*\|\||concat\s*\(\s*'%')"#,
        options: [.caseInsensitive])

    private static func leadingWildcard(_ input: FindingsInput, _ window: CaptureWindow) -> [DatabaseFinding] {
        guard let catalog = input.catalog else { return [] }
        struct Group { var table: CatalogSnapshot.Table; var column: String; var op: String; var built: Bool; var shapes: [CaptureWindow.Statement] }
        var groups: [String: Group] = [:]
        var order: [String] = []
        for s in window.statements {
            let aliases = tableAliases(s.query, catalog: catalog)
            let ns = s.query as NSString
            var seenInShape = Set<String>()
            for m in wildcardPattern.matches(in: s.query, range: NSRange(location: 0, length: ns.length)) {
                let token = ns.substring(with: m.range(at: 1))
                guard let (table, column) = resolveColumn(token, aliases: aliases, catalog: catalog),
                      (input.table(table.schema, table.name)?.liveTuples ?? 0) >= FindingsAnalysis.smallTableRows,
                      !catalog.indexes(on: table.schema, table.name).contains(where: {
                          $0.isValid && $0.definition.contains("trgm") && $0.definition.contains(column)
                      }) else { continue }
                let key = "\(table.schema).\(table.name)/\(column)"
                guard seenInShape.insert(key).inserted else { continue }
                if groups[key] == nil {
                    groups[key] = Group(table: table, column: column, op: ns.substring(with: m.range(at: 2)).uppercased(),
                                        built: !ns.substring(with: m.range(at: 3)).hasPrefix("'"), shapes: [])
                    order.append(key)
                }
                groups[key]?.shapes.append(s)
            }
        }
        return order.compactMap { key in
            guard let g = groups[key] else { return nil }
            let calls = g.shapes.reduce(Int64(0)) { $0 + $1.calls }
            let time = g.shapes.reduce(0.0) { $0 + $1.totalTimeMs }
            let share = window.totalTimeMs > 0 ? time / window.totalTimeMs : 0
            let perDay = window.perDay(calls)
            guard perDay >= 100 || share >= 0.01 else { return nil }
            let rows = input.table(g.table.schema, g.table.name)?.liveTuples ?? 0
            let mean = calls > 0 ? time / Double(calls) : 0
            let qualified = FindingText.qualified(g.table.schema, g.table.name)
            let pattern = g.built
                ? "a pattern built by concatenation (pg_stat_statements shows it as $1 || $2 …, the usual shape of '%' || term || '%')"
                : "a pattern that starts with %"
            let evidence = "The statement matches \(g.table.name).\(g.column) \(g.op) \(pattern). A pattern starting with % can't use a "
                + "btree index, so each call reads the table (\(FindingText.compact(rows)) rows). There is no trigram index on \(g.column)."
            let direction = "A trigram index on \(g.column) (pg_trgm, gin_trgm_ops) serves patterns with a leading %; full-text search fits "
                + "word searches. Check the calling code for whether the leading % is needed: a prefix search can use a plain index."
            let check = (input.mode == .sampling ? "" : "SELECT query, calls, \(input.meanColumn)\n  FROM pg_stat_statements\n WHERE query ILIKE \(FindingText.literal("%\(g.column)%like%"));\n\n")
                + "SELECT indexrelid::regclass, pg_get_indexdef(indexrelid)\n  FROM pg_index\n WHERE indrelid = \(FindingText.literal(qualified))::regclass;"
            return input.finding(
                "queries/leading-wildcard/\(qualified)/\(g.column)",
                share >= 0.05 && rows >= FindingsAnalysis.bigTableRows ? .medium : .low, .queries,
                title: "\(g.table.name).\(g.column) searched with a leading wildcard",
                summary: input.querySummary("\(input.querySource) · \(FindingText.count(Int64(perDay.rounded()))) calls/day · \(FindingText.duration(ms: mean)) mean"),
                stats: [.init("Calls / day", FindingText.compact(Int64(perDay.rounded()))),
                        .init("Mean time", FindingText.milliseconds(mean)),
                        .init("Table rows", FindingText.compact(rows)),
                        .init("Trigram index", "none")],
                evidence: evidence, direction: direction, checkSQL: check)
        }
    }

    // MARK: - Reading query text

    static let fromPattern = try! NSRegularExpression(
        pattern: #"\b(?:FROM|JOIN|UPDATE|INTO)\s+((?:"?[A-Za-z_]\w*"?\.)?"?[A-Za-z_]\w*"?)(?:\s+(?:AS\s+)?("?[A-Za-z_]\w*"?))?"#,
        options: [.caseInsensitive])

    static let notAliases: Set<String> = [
        "where", "join", "left", "right", "inner", "outer", "full", "cross", "on", "using", "group", "order", "limit", "offset",
        "set", "values", "returning", "union", "except", "intersect", "window", "having", "for", "natural", "lateral", "as", "select",
    ]

    /// alias (or table name) → table, for the tables a query names.
    static func tableAliases(_ query: String, catalog: CatalogSnapshot) -> [String: CatalogSnapshot.Table] {
        var out: [String: CatalogSnapshot.Table] = [:]
        let ns = query as NSString
        for m in fromPattern.matches(in: query, range: NSRange(location: 0, length: ns.length)) {
            guard let table = catalog.resolveTable(ns.substring(with: m.range(at: 1))) else { continue }
            out[table.name] = table
            if m.range(at: 2).location != NSNotFound {
                let alias = CatalogSnapshot.unquote(ns.substring(with: m.range(at: 2)))
                if !notAliases.contains(alias) { out[alias] = table }
            }
        }
        return out
    }

    /// `c.email` / `email` → the table that has it among the query's.
    static func resolveColumn(_ token: String, aliases: [String: CatalogSnapshot.Table],
                              catalog: CatalogSnapshot) -> (CatalogSnapshot.Table, String)? {
        let parts = token.split(separator: ".").map { CatalogSnapshot.unquote(String($0)) }
        guard let column = parts.last, !column.hasPrefix("$") else { return nil }
        if parts.count == 2 {
            guard let t = aliases[parts[0]], t.columns.contains(column) else { return nil }
            return (t, column)
        }
        let candidates = Set(aliases.values).filter { $0.columns.contains(column) }
        guard candidates.count == 1, let t = candidates.first else { return nil }
        return (t, column)
    }
}
