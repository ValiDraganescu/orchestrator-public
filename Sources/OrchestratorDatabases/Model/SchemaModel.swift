import Foundation

/// What introspection read from one connection: every visible schema with
/// its relations, functions, sequences and types. Cached per connection by
/// `DatabaseExplorerStore` and refreshed on demand.
public struct SchemaSnapshot: Sendable, Codable {
    public var schemas: [SchemaInfo]
    public var serverVersion: String
    public var takenAt: Date

    public init(schemas: [SchemaInfo], serverVersion: String, takenAt: Date = Date()) {
        self.schemas = schemas
        self.serverVersion = serverVersion
        self.takenAt = takenAt
    }

    public func relation(schema: String, name: String) -> RelationInfo? {
        schemas.first { $0.name == schema }?.relations.first { $0.name == name }
    }
}

public struct SchemaInfo: Sendable, Codable, Hashable, Identifiable {
    public var name: String
    public var relations: [RelationInfo]
    public var functions: [FunctionInfo]
    public var sequences: [String]
    public var types: [TypeInfo]
    public var id: String { name }

    public init(name: String, relations: [RelationInfo] = [], functions: [FunctionInfo] = [], sequences: [String] = [], types: [TypeInfo] = []) {
        self.name = name
        self.relations = relations
        self.functions = functions
        self.sequences = sequences
        self.types = types
    }
}

public enum RelationKind: String, Sendable, Codable, Hashable {
    case table
    case partitionedTable
    case view
    case materializedView
    case foreignTable
}

public struct RelationInfo: Sendable, Codable, Hashable, Identifiable {
    public var schema: String
    public var name: String
    public var kind: RelationKind
    /// `pg_class.reltuples` (−1 / nil when never analyzed).
    public var estimatedRows: Int64?
    /// `pg_total_relation_size`.
    public var sizeBytes: Int64?
    public var columns: [ColumnInfo]
    public var indexes: [IndexInfo]
    public var foreignKeys: [ForeignKeyInfo]
    public var comment: String?
    public var id: String { "\(schema).\(name)" }

    public init(schema: String, name: String, kind: RelationKind, estimatedRows: Int64? = nil, sizeBytes: Int64? = nil,
                columns: [ColumnInfo] = [], indexes: [IndexInfo] = [], foreignKeys: [ForeignKeyInfo] = [], comment: String? = nil) {
        self.schema = schema
        self.name = name
        self.kind = kind
        self.estimatedRows = estimatedRows
        self.sizeBytes = sizeBytes
        self.columns = columns
        self.indexes = indexes
        self.foreignKeys = foreignKeys
        self.comment = comment
    }

    /// `"schema"."name"`, quoted only where Postgres needs it.
    public var qualifiedName: String { "\(SQLIdentifier.quote(schema)).\(SQLIdentifier.quote(name))" }
}

public struct ColumnInfo: Sendable, Codable, Hashable, Identifiable {
    public var name: String
    /// `format_type(atttypid, atttypmod)`: `character varying(80)`, `uuid`, …
    public var type: String
    public var nullable: Bool
    public var defaultExpression: String?
    public var isPrimaryKey: Bool
    /// The referenced `schema.table.column` when this column is a
    /// single-column foreign key.
    public var references: String?
    public var comment: String?
    public var position: Int
    public var id: String { name }

    public init(name: String, type: String, nullable: Bool, defaultExpression: String? = nil, isPrimaryKey: Bool = false,
                references: String? = nil, comment: String? = nil, position: Int) {
        self.name = name
        self.type = type
        self.nullable = nullable
        self.defaultExpression = defaultExpression
        self.isPrimaryKey = isPrimaryKey
        self.references = references
        self.comment = comment
        self.position = position
    }
}

public struct IndexInfo: Sendable, Codable, Hashable, Identifiable {
    public var name: String
    /// `pg_get_indexdef`.
    public var definition: String
    public var isUnique: Bool
    public var isPrimary: Bool
    public var sizeBytes: Int64?
    public var id: String { name }

    public init(name: String, definition: String, isUnique: Bool, isPrimary: Bool, sizeBytes: Int64? = nil) {
        self.name = name
        self.definition = definition
        self.isUnique = isUnique
        self.isPrimary = isPrimary
        self.sizeBytes = sizeBytes
    }
}

public struct ForeignKeyInfo: Sendable, Codable, Hashable, Identifiable {
    public var name: String
    public var columns: [String]
    public var referencedSchema: String
    public var referencedTable: String
    public var referencedColumns: [String]
    public var onDelete: String
    public var id: String { name }

    public init(name: String, columns: [String], referencedSchema: String, referencedTable: String, referencedColumns: [String], onDelete: String) {
        self.name = name
        self.columns = columns
        self.referencedSchema = referencedSchema
        self.referencedTable = referencedTable
        self.referencedColumns = referencedColumns
        self.onDelete = onDelete
    }
}

public struct FunctionInfo: Sendable, Codable, Hashable, Identifiable {
    public var schema: String
    public var name: String
    /// `pg_get_function_identity_arguments`.
    public var arguments: String
    public var returns: String
    /// `function`, `procedure`, `aggregate`, `window`.
    public var kind: String
    public var id: String { "\(schema).\(name)(\(arguments))" }

    public init(schema: String, name: String, arguments: String, returns: String, kind: String) {
        self.schema = schema
        self.name = name
        self.arguments = arguments
        self.returns = returns
        self.kind = kind
    }
}

public struct TypeInfo: Sendable, Codable, Hashable, Identifiable {
    public var schema: String
    public var name: String
    /// `enum`, `domain`, `composite`, `range`.
    public var kind: String
    /// Enum labels in their sort order; empty for other kinds.
    public var enumLabels: [String]
    public var id: String { "\(schema).\(name)" }

    public init(schema: String, name: String, kind: String, enumLabels: [String] = []) {
        self.schema = schema
        self.name = name
        self.kind = kind
        self.enumLabels = enumLabels
    }
}

/// Quoting of SQL identifiers, the way `quote_ident` does it.
public enum SQLIdentifier {
    public static func quote(_ name: String) -> String {
        let plain = name.first.map { $0 == "_" || ($0.isLetter && $0.isLowercase) } ?? false
            && name.allSatisfy { $0 == "_" || $0.isNumber || ($0.isLetter && $0.isLowercase && $0.isASCII) }
        if plain && !reserved.contains(name) { return name }
        return "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Words that must be quoted even when lower-case (the common ones).
    static let reserved: Set<String> = [
        "all", "analyse", "analyze", "and", "any", "array", "as", "asc", "asymmetric", "both", "case", "cast", "check",
        "collate", "column", "constraint", "create", "current_catalog", "current_date", "current_role", "current_time",
        "current_timestamp", "current_user", "default", "deferrable", "desc", "distinct", "do", "else", "end", "except",
        "false", "fetch", "for", "foreign", "from", "grant", "group", "having", "in", "initially", "intersect", "into",
        "lateral", "leading", "limit", "localtime", "localtimestamp", "not", "null", "offset", "on", "only", "or", "order",
        "placing", "primary", "references", "returning", "select", "session_user", "some", "symmetric", "system_user",
        "table", "then", "to", "trailing", "true", "union", "unique", "user", "using", "variadic", "when", "where",
        "window", "with",
    ]
}

/// Quoting of SQL string literals, the way `quote_literal` does it
/// (`standard_conforming_strings = on`, the default since 9.1; a value with
/// a backslash becomes an `E''` literal so it means the same either way).
public enum SQLLiteral {
    public static func quote(_ value: String) -> String {
        let doubled = value.replacingOccurrences(of: "'", with: "''")
        if value.contains("\\") {
            return "E'" + doubled.replacingOccurrences(of: "\\", with: "\\\\") + "'"
        }
        return "'" + doubled + "'"
    }
}
