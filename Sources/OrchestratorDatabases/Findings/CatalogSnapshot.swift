import Foundation

/// The structure the analyzers need beside the counters: tables (size,
/// columns), indexes (key columns, unique / primary / constraint, method,
/// predicate, definition), foreign keys, and the oldest open transaction.
/// Read from the catalogs in one read-only script (`sql`).
public struct CatalogSnapshot: Codable, Hashable, Sendable {
    public struct Table: Codable, Hashable, Sendable {
        public var schema: String
        public var name: String
        public var sizeBytes: Int64
        public var columns: [String]

        public init(schema: String, name: String, sizeBytes: Int64, columns: [String]) {
            self.schema = schema
            self.name = name
            self.sizeBytes = sizeBytes
            self.columns = columns
        }
    }

    public struct Index: Codable, Hashable, Sendable {
        public var schema: String
        public var table: String
        public var name: String
        /// Key columns in order; nil = an expression.
        public var columns: [String?]
        public var isUnique: Bool
        public var isPrimary: Bool
        /// Backs a primary key, unique or exclusion constraint.
        public var backsConstraint: Bool
        public var isValid: Bool
        /// `btree`, `gin`, `gist`, `hash`, `brin`, …
        public var method: String
        /// A partial index's WHERE.
        public var predicate: String?
        /// `pg_get_indexdef`.
        public var definition: String
        public var sizeBytes: Int64

        public init(schema: String, table: String, name: String, columns: [String?], isUnique: Bool = false, isPrimary: Bool = false,
                    backsConstraint: Bool = false, isValid: Bool = true, method: String = "btree", predicate: String? = nil,
                    definition: String = "", sizeBytes: Int64 = 0) {
            self.schema = schema
            self.table = table
            self.name = name
            self.columns = columns
            self.isUnique = isUnique
            self.isPrimary = isPrimary
            self.backsConstraint = backsConstraint
            self.isValid = isValid
            self.method = method
            self.predicate = predicate
            self.definition = definition
            self.sizeBytes = sizeBytes
        }

        /// `(customer_id, due_at)`; an expression shows as `(expr)`.
        public var columnList: String {
            "(" + columns.map { $0 ?? "(expr)" }.joined(separator: ", ") + ")"
        }
    }

    public struct ForeignKey: Codable, Hashable, Sendable {
        public var schema: String
        public var table: String
        public var name: String
        public var columns: [String]
        /// `billing.invoices` (as `regclass` prints it).
        public var referencedTable: String

        public init(schema: String, table: String, name: String, columns: [String], referencedTable: String) {
            self.schema = schema
            self.table = table
            self.name = name
            self.columns = columns
            self.referencedTable = referencedTable
        }
    }

    public var tables: [Table]
    public var indexes: [Index]
    public var foreignKeys: [ForeignKey]
    /// Age of the oldest open transaction of another session, seconds
    /// (nil when none, or hidden from this role).
    public var oldestTransactionAge: TimeInterval?

    public init(tables: [Table], indexes: [Index], foreignKeys: [ForeignKey], oldestTransactionAge: TimeInterval? = nil) {
        self.tables = tables
        self.indexes = indexes
        self.foreignKeys = foreignKeys
        self.oldestTransactionAge = oldestTransactionAge
    }

    public func table(_ schema: String, _ name: String) -> Table? {
        tables.first { $0.schema == schema && $0.name == name }
    }

    public func indexes(on schema: String, _ table: String) -> [Index] {
        indexes.filter { $0.schema == schema && $0.table == table }
    }

    public func index(_ schema: String, _ name: String) -> Index? {
        indexes.first { $0.schema == schema && $0.name == name }
    }

    /// A table by a name as a query writes it (`invoices`, `billing.invoices`,
    /// `"Invoices"`): qualified → exact, bare → the one table of that name
    /// (public first when several schemas have it).
    public func resolveTable(_ written: String) -> Table? {
        let parts = written.split(separator: ".").map { Self.unquote(String($0)) }
        if parts.count >= 2 { return table(parts[parts.count - 2], parts[parts.count - 1]) }
        guard let name = parts.first else { return nil }
        let matches = tables.filter { $0.name == name }
        return matches.first { $0.schema == "public" } ?? matches.first
    }

    static func unquote(_ s: String) -> String {
        s.hasPrefix("\"") && s.hasSuffix("\"") && s.count >= 2 ? String(s.dropFirst().dropLast()) : s.lowercased()
    }

    // MARK: - Reading it

    static func sql(_ profile: ServerProfile, schemas: [String]) -> String {
        let keyCount = profile.versionNumber >= 110_000 ? "i.indnkeyatts" : "i.indnatts"
        let nsp = ReadingQueries.schemaFilter("n.nspname", schemas: schemas)
        return """
            SELECT n.nspname, c.relname, pg_table_size(c.oid)::bigint,
                   (SELECT string_agg(a.attname, chr(31) ORDER BY a.attnum) FROM pg_attribute a
                     WHERE a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped)
              FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE c.relkind IN ('r', 'p', 'm') AND \(nsp);
            SELECT n.nspname, t.relname, ic.relname, i.indisunique, i.indisprimary,
                   EXISTS (SELECT 1 FROM pg_constraint con WHERE con.conindid = i.indexrelid AND con.conrelid = i.indrelid
                                                             AND con.contype IN ('p', 'u', 'x')),
                   i.indisvalid, am.amname, pg_get_expr(i.indpred, i.indrelid), pg_get_indexdef(i.indexrelid),
                   pg_relation_size(i.indexrelid)::bigint,
                   (SELECT string_agg(coalesce(a.attname, ''), chr(31) ORDER BY k.n)
                      FROM generate_series(0, \(keyCount) - 1) AS k(n)
                      LEFT JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = i.indkey[k.n] AND i.indkey[k.n] <> 0)
              FROM pg_index i
              JOIN pg_class ic ON ic.oid = i.indexrelid
              JOIN pg_class t ON t.oid = i.indrelid
              JOIN pg_namespace n ON n.oid = t.relnamespace
              JOIN pg_am am ON am.oid = ic.relam
             WHERE \(nsp);
            SELECT n.nspname, c.relname, con.conname, con.confrelid::regclass::text,
                   (SELECT string_agg(a.attname, chr(31) ORDER BY k.n)
                      FROM unnest(con.conkey) WITH ORDINALITY AS k(attnum, n)
                      JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = k.attnum)
              FROM pg_constraint con JOIN pg_class c ON c.oid = con.conrelid JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE con.contype = 'f' AND \(nsp);
            SELECT extract(epoch FROM now() - min(xact_start))::float8
              FROM pg_stat_activity WHERE xact_start IS NOT NULL AND pid <> pg_backend_pid();
            """
    }

    static func parse(_ run: QueryRun) throws -> CatalogSnapshot {
        guard run.statements.count == 4 else {
            throw DatabaseClientError("Reading the catalogs came back with \(run.statements.count) results, expected 4.")
        }
        let t = ResultRows(run.statements[0])
        let tables = (0..<t.count).compactMap { row -> Table? in
            guard let schema = t.string(row, 0), let name = t.string(row, 1) else { return nil }
            return Table(schema: schema, name: name, sizeBytes: t.int64(row, 2) ?? 0, columns: t.list(row, 3))
        }
        let x = ResultRows(run.statements[1])
        let indexes = (0..<x.count).compactMap { row -> Index? in
            guard let schema = x.string(row, 0), let table = x.string(row, 1), let name = x.string(row, 2) else { return nil }
            return Index(schema: schema, table: table, name: name, columns: x.list(row, 11).map { $0.isEmpty ? nil : $0 },
                         isUnique: x.bool(row, 3) ?? false, isPrimary: x.bool(row, 4) ?? false, backsConstraint: x.bool(row, 5) ?? false,
                         isValid: x.bool(row, 6) ?? true, method: x.string(row, 7) ?? "btree", predicate: x.string(row, 8),
                         definition: x.string(row, 9) ?? "", sizeBytes: x.int64(row, 10) ?? 0)
        }
        let f = ResultRows(run.statements[2])
        let fks = (0..<f.count).compactMap { row -> ForeignKey? in
            guard let schema = f.string(row, 0), let table = f.string(row, 1), let name = f.string(row, 2) else { return nil }
            return ForeignKey(schema: schema, table: table, name: name, columns: f.list(row, 4), referencedTable: f.string(row, 3) ?? "")
        }
        let age = ResultRows(run.statements[3]).double(0, 0)
        return CatalogSnapshot(tables: tables, indexes: indexes, foreignKeys: fks, oldestTransactionAge: age)
    }
}
