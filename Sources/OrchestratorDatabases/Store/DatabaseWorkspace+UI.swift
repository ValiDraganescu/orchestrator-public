import Foundation
import OrchestratorCore

// View-model helpers of the Databases tool window: the pure logic behind the
// views (tree rows, statement at the caret, URL parsing, copy / export
// formats, local sorting), kept here so it is testable without the app.

// MARK: - Console tabs

extension DatabaseWorkspace {
    /// Opens a console tab and selects it (the page switches to the console).
    @discardableResult
    public func openConsole(title: String? = nil, sql: String = "", connectionID: UUID?, savedQueryID: String? = nil,
                            parameterValues: [String: String?] = [:]) -> ConsoleTab {
        let tab = ConsoleTab(title: title ?? nextConsoleTitle(), connectionID: connectionID ?? selectedConnectionID, sql: sql,
                             savedQueryID: savedQueryID, parameterValues: parameterValues)
        consoles.append(tab)
        selectedConsoleID = tab.id
        if let id = tab.connectionID { selectedConnectionID = id }
        page = .console
        return tab
    }

    /// `console 3`: one more than the highest numbered console.
    public func nextConsoleTitle() -> String {
        let numbers = consoles.compactMap { tab -> Int? in
            guard tab.title.hasPrefix("console ") else { return nil }
            return Int(tab.title.dropFirst("console ".count))
        }
        return "console \((numbers.max() ?? 0) + 1)"
    }

    /// Closes a tab; the selection moves to its neighbour.
    public func closeConsole(_ id: UUID) {
        guard let i = consoles.firstIndex(where: { $0.id == id }) else { return }
        consoles.remove(at: i)
        if selectedConsoleID == id {
            selectedConsoleID = consoles.isEmpty ? nil : consoles[min(i, consoles.count - 1)].id
        }
    }

    public var selectedConsole: ConsoleTab? {
        consoles.first { $0.id == selectedConsoleID } ?? consoles.first
    }

    public func updateConsole(_ id: UUID, _ change: (inout ConsoleTab) -> Void) {
        guard let i = consoles.firstIndex(where: { $0.id == id }) else { return }
        var tab = consoles[i]
        change(&tab)
        if tab != consoles[i] { consoles[i] = tab }
    }

    public func toggleExpanded(_ key: String) {
        if expanded.contains(key) { expanded.remove(key) } else { expanded.insert(key) }
    }
}

// MARK: - Statement at the caret

extension SQLScript {
    /// Each statement's span in UTF-16 units of the text, trimmed of
    /// surrounding whitespace, without its `;`. `full` is the span up to
    /// and including the `;` (where a caret still belongs to it).
    public struct StatementSpan: Equatable, Sendable {
        public var range: NSRange
        public var full: NSRange
    }

    public static func statementSpans(_ text: String) -> [StatementSpan] {
        var spans: [StatementSpan] = []
        var segmentStart = 0
        var position = 0
        var segment = ""
        let ns = text as NSString
        func close(end: Int, fullEnd: Int) {
            defer { segment = "" }
            guard !strippingComments(segment).isEmpty else { return }
            var lo = segmentStart
            var hi = end
            let whitespace = CharacterSet.whitespacesAndNewlines
            while lo < hi, let scalar = UnicodeScalar(ns.character(at: lo)), whitespace.contains(scalar) { lo += 1 }
            while hi > lo, let scalar = UnicodeScalar(ns.character(at: hi - 1)), whitespace.contains(scalar) { hi -= 1 }
            spans.append(StatementSpan(range: NSRange(location: lo, length: hi - lo),
                                       full: NSRange(location: segmentStart, length: fullEnd - segmentStart)))
        }
        scan(text) { token in
            switch token {
            case .semicolon:
                close(end: position, fullEnd: position + 1)
                position += 1
                segmentStart = position
            case .text(let t), .quoted(let t), .comment(let t), .word(let t), .parameter(let t):
                segment += t
                position += t.utf16.count
            }
        }
        close(end: position, fullEnd: position)
        return spans
    }

    /// The statement the caret (a UTF-16 offset) is in: the one whose span
    /// up to its `;` holds it; in the blank tail after the last statement,
    /// the last one; before the first, the first.
    public static func statement(atUTF16 caret: Int, in text: String) -> (range: NSRange, sql: String)? {
        let spans = statementSpans(text)
        guard !spans.isEmpty else { return nil }
        let ns = text as NSString
        let hit = spans.first { caret >= $0.full.location && caret <= NSMaxRange($0.full) }
            ?? spans.last { NSMaxRange($0.full) <= caret }
            ?? spans[0]
        return (hit.range, ns.substring(with: hit.range))
    }
}

// MARK: - Connection URLs

/// `postgres://user:password@host:port/db?sslmode=require`, as pasted into
/// the connection sheet or found in a `.env`.
public struct PostgresURL: Equatable, Sendable {
    public var host: String
    public var port: Int
    public var database: String
    public var user: String
    public var password: String?
    public var sslMode: SSLMode?

    public static func parse(_ text: String) -> PostgresURL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard trimmed.hasPrefix("postgres://") || trimmed.hasPrefix("postgresql://"),
              let components = URLComponents(string: trimmed) else { return nil }
        let database = components.path.hasPrefix("/") ? String(components.path.dropFirst()) : components.path
        let ssl = components.queryItems?.first { $0.name == "sslmode" }?.value.flatMap(SSLMode.init(rawValue:))
        return PostgresURL(
            host: components.host?.isEmpty == false ? components.host! : "localhost",
            port: components.port ?? 5432,
            database: database.removingPercentEncoding ?? database,
            user: components.user?.removingPercentEncoding ?? components.user ?? "",
            password: components.password?.removingPercentEncoding ?? components.password,
            sslMode: ssl
        )
    }

    /// The first postgres URL of a `.env` file: `DATABASE_URL` first, then
    /// any variable holding one.
    public static func detect(inDotEnv text: String) -> (variable: String, url: String)? {
        let vars = EnvVar.parseDotEnv(text)
        let urls = vars.filter { parse($0.value) != nil }
        guard let pick = urls.first(where: { $0.name == "DATABASE_URL" }) ?? urls.first else { return nil }
        return (pick.name, pick.value)
    }
}

// MARK: - Tree

/// The groups under a schema in the connections tree.
public enum DatabaseTreeGroup: String, CaseIterable, Sendable {
    case tables
    case views
    case materializedViews
    case functions
    case sequences
    case types

    public var title: String {
        switch self {
        case .tables: return "tables"
        case .views: return "views"
        case .materializedViews: return "materialized views"
        case .functions: return "functions"
        case .sequences: return "sequences"
        case .types: return "types"
        }
    }

    func relations(_ schema: SchemaInfo) -> [RelationInfo] {
        switch self {
        case .tables: return schema.relations.filter { $0.kind == .table || $0.kind == .partitionedTable || $0.kind == .foreignTable }
        case .views: return schema.relations.filter { $0.kind == .view }
        case .materializedViews: return schema.relations.filter { $0.kind == .materializedView }
        default: return []
        }
    }
}

/// One row of the flattened connections tree (a `LazyVStack` draws them).
public struct DatabaseTreeRow: Identifiable, Sendable {
    public enum Kind: Sendable {
        case connection(DatabaseConnection)
        case schema(connectionID: UUID, name: String)
        case group(connectionID: UUID, schema: String, group: DatabaseTreeGroup, count: Int)
        case relation(connectionID: UUID, RelationInfo)
        case column(ColumnInfo)
        case indexes(connectionID: UUID, RelationInfo)
        case function(FunctionInfo)
        case sequence(String)
        case type(TypeInfo)
        /// A line of text (reading the schema, an error, nothing found).
        case note(String, isError: Bool)
    }

    /// The expansion key, also the row's identity.
    public var id: String
    public var depth: Int
    public var kind: Kind
    public var isExpandable: Bool
    public var isExpanded: Bool
}

public enum DatabaseTree {
    public static func connectionKey(_ id: UUID) -> String { "connection:\(id.uuidString)" }
    public static func schemaKey(_ id: UUID, _ schema: String) -> String { "schema:\(id.uuidString):\(schema)" }
    public static func groupKey(_ id: UUID, _ schema: String, _ group: DatabaseTreeGroup) -> String { "group:\(id.uuidString):\(schema):\(group.rawValue)" }
    public static func relationKey(_ id: UUID, _ schema: String, _ name: String) -> String { "rel:\(id.uuidString):\(schema).\(name)" }

    /// The rows to draw. A non-empty `filter` shows only objects whose name
    /// contains it (case-insensitively) with their parents, expanded
    /// whatever `expanded` says; a table's columns still need it expanded.
    public static func rows(connections: [DatabaseConnection], status: [UUID: ConnectionStatus], schemas: [UUID: SchemaSnapshot],
                            schemaErrors: [UUID: String], expanded: Set<String>, filter: String) -> [DatabaseTreeRow] {
        let needle = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtering = !needle.isEmpty
        func matches(_ name: String) -> Bool { name.lowercased().contains(needle) }
        var out: [DatabaseTreeRow] = []

        for conn in connections {
            let ckey = connectionKey(conn.id)
            let snapshot = schemas[conn.id]
            let open = expanded.contains(ckey) || (filtering && snapshot != nil)
            var children: [DatabaseTreeRow] = []
            if open {
                if let snapshot {
                    for schema in snapshot.schemas {
                        let rows = schemaRows(conn.id, schema, expanded: expanded, filtering: filtering, matches: matches)
                        if filtering && rows.isEmpty { continue }
                        children.append(contentsOf: rows)
                    }
                    if snapshot.schemas.isEmpty { children.append(note(conn.id, "No schemas visible.", depth: 1)) }
                } else if let error = schemaErrors[conn.id] {
                    children.append(note(conn.id, error, depth: 1, isError: true))
                } else if case .failed(let message) = status[conn.id] {
                    children.append(note(conn.id, message, depth: 1, isError: true))
                } else if !filtering {
                    children.append(note(conn.id, "Reading the schema…", depth: 1))
                }
            }
            if filtering && children.isEmpty && !matches(conn.name) { continue }
            out.append(DatabaseTreeRow(id: ckey, depth: 0, kind: .connection(conn), isExpandable: true, isExpanded: open))
            out.append(contentsOf: children)
        }
        return out
    }

    private static func note(_ id: UUID, _ text: String, depth: Int, isError: Bool = false) -> DatabaseTreeRow {
        DatabaseTreeRow(id: "note:\(id.uuidString):\(depth):\(text)", depth: depth, kind: .note(text, isError: isError),
                        isExpandable: false, isExpanded: false)
    }

    private static func schemaRows(_ cid: UUID, _ schema: SchemaInfo, expanded: Set<String>, filtering: Bool,
                                   matches: (String) -> Bool) -> [DatabaseTreeRow] {
        let skey = schemaKey(cid, schema.name)
        let open = filtering || expanded.contains(skey)
        var children: [DatabaseTreeRow] = []
        if open {
            for group in DatabaseTreeGroup.allCases {
                let gkey = groupKey(cid, schema.name, group)
                var items: [DatabaseTreeRow] = []
                let gopen = filtering || expanded.contains(gkey)
                var count = 0
                switch group {
                case .tables, .views, .materializedViews:
                    let rels = group.relations(schema).filter { !filtering || matches($0.name) }
                    count = rels.count
                    if gopen {
                        for rel in rels {
                            let rkey = relationKey(cid, schema.name, rel.name)
                            let ropen = expanded.contains(rkey)
                            items.append(DatabaseTreeRow(id: rkey, depth: 3, kind: .relation(connectionID: cid, rel),
                                                         isExpandable: !rel.columns.isEmpty, isExpanded: ropen))
                            if ropen {
                                for col in rel.columns {
                                    items.append(DatabaseTreeRow(id: "\(rkey):col:\(col.name)", depth: 4, kind: .column(col),
                                                                 isExpandable: false, isExpanded: false))
                                }
                                if !rel.indexes.isEmpty {
                                    items.append(DatabaseTreeRow(id: "\(rkey):indexes", depth: 4, kind: .indexes(connectionID: cid, rel),
                                                                 isExpandable: false, isExpanded: false))
                                }
                            }
                        }
                    }
                case .functions:
                    let fns = schema.functions.filter { !filtering || matches($0.name) }
                    count = fns.count
                    if gopen {
                        items = fns.map { DatabaseTreeRow(id: "\(gkey):\($0.id)", depth: 3, kind: .function($0), isExpandable: false, isExpanded: false) }
                    }
                case .sequences:
                    let seqs = schema.sequences.filter { !filtering || matches($0) }
                    count = seqs.count
                    if gopen {
                        items = seqs.map { DatabaseTreeRow(id: "\(gkey):\($0)", depth: 3, kind: .sequence($0), isExpandable: false, isExpanded: false) }
                    }
                case .types:
                    let types = schema.types.filter { !filtering || matches($0.name) }
                    count = types.count
                    if gopen {
                        items = types.map { DatabaseTreeRow(id: "\(gkey):\($0.id)", depth: 3, kind: .type($0), isExpandable: false, isExpanded: false) }
                    }
                }
                guard count > 0 else { continue }
                children.append(DatabaseTreeRow(id: gkey, depth: 2, kind: .group(connectionID: cid, schema: schema.name, group: group, count: count),
                                                isExpandable: true, isExpanded: gopen))
                children.append(contentsOf: items)
            }
        }
        if filtering && children.isEmpty { return [] }
        return [DatabaseTreeRow(id: skey, depth: 1, kind: .schema(connectionID: cid, name: schema.name), isExpandable: true, isExpanded: open)]
            + children
    }

    /// `318k`, `1.2M`, `12.4k`, `9`.
    public static func shortCount(_ n: Int64) -> String {
        let v = Double(n)
        switch n {
        case ..<0: return "?"
        case ..<1_000: return "\(n)"
        case ..<10_000: return String(format: "%.1fk", v / 1_000).replacingOccurrences(of: ".0k", with: "k")
        case ..<1_000_000: return "\(Int((v / 1_000).rounded()))k"
        case ..<10_000_000: return String(format: "%.1fM", v / 1_000_000).replacingOccurrences(of: ".0M", with: "M")
        case ..<1_000_000_000: return "\(Int((v / 1_000_000).rounded()))M"
        default: return String(format: "%.1fB", v / 1_000_000_000)
        }
    }
}

extension SchemaSnapshot {
    /// The foreign keys elsewhere that point at a table ("Referenced by").
    public func references(to schema: String, _ table: String) -> [(relation: RelationInfo, foreignKey: ForeignKeyInfo)] {
        var out: [(RelationInfo, ForeignKeyInfo)] = []
        for s in schemas {
            for rel in s.relations {
                for fk in rel.foreignKeys where fk.referencedSchema == schema && fk.referencedTable == table {
                    out.append((rel, fk))
                }
            }
        }
        return out
    }

    /// An enum type by name as `pg_prepared_statements` or `format_type`
    /// spells it (`billing.invoice_status` or `invoice_status`).
    public func enumType(named name: String) -> TypeInfo? {
        let bare = name.split(separator: ".").last.map(String.init) ?? name
        let unquoted = bare.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        let all = schemas.flatMap(\.types).filter { $0.kind == "enum" }
        if name.contains(".") {
            let schema = String(name.split(separator: ".").first ?? "")
            if let hit = all.first(where: { $0.schema == schema && $0.name == unquoted }) { return hit }
        }
        return all.first { $0.name == unquoted }
    }
}

// MARK: - Results: sorting, copy and export

extension ResultColumn {
    /// Integer, numeric and floating types (right-aligned, sorted as numbers).
    public var isNumeric: Bool {
        if [20, 21, 23, 26, 700, 701, 790, 1700].contains(typeOID) { return true }
        guard let t = typeName?.lowercased() else { return false }
        return ["int2", "int4", "int8", "smallint", "integer", "bigint", "numeric", "decimal", "float4", "float8", "real",
                "double precision", "oid", "money"].contains(t) || t.hasPrefix("numeric(")
    }

    public var isBoolean: Bool { typeOID == 16 || typeName == "bool" || typeName == "boolean" }
    public var isJSON: Bool { typeOID == 114 || typeOID == 3802 || typeName == "json" || typeName == "jsonb" }

    /// What the grid shows under the column's name.
    public var typeLabel: String { typeName ?? "oid \(typeOID)" }
}

public enum ResultSort {
    /// Row indices in sorted order; NULLs last either way.
    public static func order(_ rows: [[String?]], column: Int, ascending: Bool, numeric: Bool) -> [Int] {
        rows.indices.sorted { a, b in
            let x = column < rows[a].count ? rows[a][column] : nil
            let y = column < rows[b].count ? rows[b][column] : nil
            switch (x, y) {
            case (nil, nil): return a < b
            case (nil, _): return false
            case (_, nil): return true
            case let (x?, y?):
                if x == y { return a < b }
                if numeric, let dx = Double(x), let dy = Double(y) { return ascending ? dx < dy : dx > dy }
                let r = x.localizedStandardCompare(y)
                return ascending ? r == .orderedAscending : r == .orderedDescending
            }
        }
    }
}

public enum ResultFormat: String, CaseIterable, Sendable {
    case tsv
    case csv
    case json
    case insert

    public var title: String {
        switch self {
        case .tsv: return "TSV"
        case .csv: return "CSV"
        case .json: return "JSON"
        case .insert: return "INSERT"
        }
    }

    /// The rows in this format. `table` names the INSERT target (default
    /// `the_table`).
    public func render(columns: [ResultColumn], rows: [[String?]], table: String? = nil, header: Bool = true) -> String {
        switch self {
        case .tsv:
            let clean: (String) -> String = { $0.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
            var lines = header ? [columns.map { clean($0.name) }.joined(separator: "\t")] : []
            lines += rows.map { row in row.map { $0.map(clean) ?? "" }.joined(separator: "\t") }
            return lines.joined(separator: "\n")
        case .csv:
            func field(_ s: String) -> String {
                s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" })
                    ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
            }
            var lines = header ? [columns.map { field($0.name) }.joined(separator: ",")] : []
            lines += rows.map { row in row.map { $0.map(field) ?? "" }.joined(separator: ",") }
            return lines.joined(separator: "\n") + "\n"
        case .json:
            let objects = rows.map { row -> String in
                let pairs = columns.enumerated().map { i, col in
                    Self.jsonString(col.name) + ": " + Self.jsonValue(i < row.count ? row[i] : nil, col)
                }
                return "{ " + pairs.joined(separator: ", ") + " }"
            }
            return objects.isEmpty ? "[]" : "[\n  " + objects.joined(separator: ",\n  ") + "\n]"
        case .insert:
            let target = table ?? "the_table"
            let names = columns.map { SQLIdentifier.quote($0.name) }.joined(separator: ", ")
            return rows.map { row in
                let values = columns.enumerated().map { i, col -> String in
                    guard i < row.count, let v = row[i] else { return "NULL" }
                    if col.isNumeric, Double(v) != nil { return v }
                    if col.isBoolean, v == "t" || v == "f" { return v == "t" ? "true" : "false" }
                    return SQLLiteral.quote(v)
                }
                return "INSERT INTO \(target) (\(names)) VALUES (\(values.joined(separator: ", ")));"
            }.joined(separator: "\n")
        }
    }

    static func jsonString(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return "\"\"" }
        return text
    }

    static func jsonValue(_ value: String?, _ column: ResultColumn) -> String {
        guard let value else { return "null" }
        if column.isNumeric, Double(value) != nil, !value.contains("Infinity"), !value.contains("NaN") { return value }
        if column.isBoolean { return value == "t" ? "true" : value == "f" ? "false" : jsonString(value) }
        if column.isJSON, let data = value.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let again = try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]),
           let text = String(data: again, encoding: .utf8) {
            return text
        }
        return jsonString(value)
    }

    /// A json / jsonb value indented for the record panel; nil when it
    /// doesn't parse.
    public static func prettyJSON(_ value: String) -> String? {
        guard let data = value.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed, .prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(data: pretty, encoding: .utf8)
    }
}

// MARK: - Table browse

public enum TableBrowseQuery {
    /// `SELECT * FROM t [WHERE …] [ORDER BY …] LIMIT n OFFSET m`. Runs
    /// through `executeReadOnly`, so whatever is typed in WHERE can't write.
    public static func sql(_ relation: RelationInfo, where filter: String, orderBy: String, limit: Int, offset: Int) -> String {
        var sql = "SELECT * FROM \(relation.qualifiedName)"
        let w = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let o = orderBy.trimmingCharacters(in: .whitespacesAndNewlines)
        if !w.isEmpty { sql += " WHERE \(w)" }
        if !o.isEmpty { sql += " ORDER BY \(o)" }
        sql += " LIMIT \(limit)"
        if offset > 0 { sql += " OFFSET \(offset)" }
        return sql
    }

    /// `column = 'value'` for following a foreign key (NULL → `IS NULL`).
    public static func equals(_ column: String, _ value: String?) -> String {
        guard let value else { return "\(SQLIdentifier.quote(column)) IS NULL" }
        return "\(SQLIdentifier.quote(column)) = \(SQLLiteral.quote(value))"
    }
}
