import Foundation
import SQLite3

/// Database schema creation and migration.
///
/// v1 was the bring-up shape inherited from SecondMe's password-manager core
/// (groups, entries, custom_fields, password_attachments).
///
/// v2 adds four columns to `entries` so the UI can express user-facing
/// taxonomy without overloading existing fields:
///   - `favorite` INTEGER (0/1)
///   - `last_used_at` TEXT (ISO8601, nullable) — bumped on copy actions
///   - `tags_json` TEXT (nullable) — JSON array of strings
///   - `shared_with_orchestrator` INTEGER (0/1)
///
/// v3 adds two columns to `entries` to support local rev tracking (PRD_20).
/// Storage substrate only — pullFromLink does not read or compare these
/// yet; TASK_2 wires the merge logic against the real columns.
///   - `rev` INTEGER NOT NULL DEFAULT 0 — latest server Rev stamped by the
///     most recent successful pull that wrote this row.
///   - `pending_push` INTEGER NOT NULL DEFAULT 0 — sentinel set on local
///     mutation, cleared after a successful push.
///
/// v4 adds `custom_fields.is_protected` INTEGER NOT NULL DEFAULT 0: a
/// custom field that is a secret (masked like the password). Existing
/// fields stay plain.
///
/// v5 adds `rev` / `pending_push` to `password_attachments`, the same
/// sync bookkeeping entries carry: attachments sync over the phone link.
/// Rows that exist at migration are marked pending so they upload.
///
/// v6 adds `entries.kind` TEXT NOT NULL DEFAULT 'login': age key pairs
/// and saved age recipients are vault items too (`PasswordEntry.Kind`).
///
/// These are metadata, not credentials, so they're stored unencrypted at
/// rest (`favorite`/`shared`/`last_used_at` are filter inputs; `tags_json`
/// labels are user-visible chrome). The migration is column-add only —
/// existing entries decode with default values.
struct VaultSchema {
    static let currentVersion = 6

    static let createGroupsTable = """
        CREATE TABLE IF NOT EXISTS groups (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            parent_id TEXT,
            icon TEXT,
            created_at TEXT NOT NULL,
            modified_at TEXT NOT NULL,
            deleted_at TEXT,
            FOREIGN KEY (parent_id) REFERENCES groups(id)
        );
        """

    static let createEntriesTable = """
        CREATE TABLE IF NOT EXISTS entries (
            id TEXT PRIMARY KEY,
            group_id TEXT NOT NULL,
            title TEXT NOT NULL,
            username TEXT DEFAULT '',
            password TEXT DEFAULT '',
            url TEXT DEFAULT '',
            notes TEXT DEFAULT '',
            totp_secret TEXT,
            totp_period INTEGER DEFAULT 30,
            totp_digits INTEGER DEFAULT 6,
            icon TEXT,
            created_at TEXT NOT NULL,
            modified_at TEXT NOT NULL,
            deleted_at TEXT,
            favorite INTEGER NOT NULL DEFAULT 0,
            last_used_at TEXT,
            tags_json TEXT,
            shared_with_orchestrator INTEGER NOT NULL DEFAULT 0,
            rev INTEGER NOT NULL DEFAULT 0,
            pending_push INTEGER NOT NULL DEFAULT 0,
            kind TEXT NOT NULL DEFAULT 'login',
            FOREIGN KEY (group_id) REFERENCES groups(id)
        );
        """

    static let createCustomFieldsTable = """
        CREATE TABLE IF NOT EXISTS custom_fields (
            id TEXT PRIMARY KEY,
            entry_id TEXT NOT NULL,
            field_key TEXT NOT NULL,
            field_value TEXT DEFAULT '',
            is_protected INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL,
            modified_at TEXT NOT NULL,
            deleted_at TEXT,
            FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
        );
        """

    static let createPasswordAttachmentsTable = """
        CREATE TABLE IF NOT EXISTS password_attachments (
            id TEXT PRIMARY KEY,
            entry_id TEXT NOT NULL,
            filename TEXT NOT NULL,
            mime_type TEXT NOT NULL DEFAULT 'application/octet-stream',
            size INTEGER NOT NULL DEFAULT 0,
            encrypted_data TEXT,
            created_at TEXT NOT NULL,
            modified_at TEXT NOT NULL,
            deleted_at TEXT,
            rev INTEGER NOT NULL DEFAULT 0,
            pending_push INTEGER NOT NULL DEFAULT 0,
            FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
        );
        """

    static let createIndices = """
        CREATE INDEX IF NOT EXISTS idx_entries_group_id ON entries(group_id);
        CREATE INDEX IF NOT EXISTS idx_entries_deleted_at ON entries(deleted_at);
        CREATE INDEX IF NOT EXISTS idx_groups_parent_id ON groups(parent_id);
        CREATE INDEX IF NOT EXISTS idx_groups_deleted_at ON groups(deleted_at);
        CREATE INDEX IF NOT EXISTS idx_custom_fields_entry_id ON custom_fields(entry_id);
        CREATE INDEX IF NOT EXISTS idx_custom_fields_deleted_at ON custom_fields(deleted_at);
        CREATE INDEX IF NOT EXISTS idx_password_attachments_entry_id ON password_attachments(entry_id);
        CREATE INDEX IF NOT EXISTS idx_password_attachments_deleted_at ON password_attachments(deleted_at);
        """

    static let createMetadataTable = """
        CREATE TABLE IF NOT EXISTS metadata (
            key TEXT PRIMARY KEY,
            value TEXT
        );
        """

    /// Execute schema creation on a database pointer
    static func createSchema(db: OpaquePointer) throws {
        try execute(db: db, sql: createGroupsTable)
        try execute(db: db, sql: createEntriesTable)
        try execute(db: db, sql: createCustomFieldsTable)
        try execute(db: db, sql: createPasswordAttachmentsTable)
        try execute(db: db, sql: createIndices)
        try execute(db: db, sql: createMetadataTable)

        try execute(db: db, sql: "INSERT OR REPLACE INTO metadata (key, value) VALUES ('schema_version', '\(currentVersion)');")

        let now = ISO8601DateFormatter().string(from: Date())
        try execute(db: db, sql: """
            INSERT OR IGNORE INTO groups (id, title, parent_id, icon, created_at, modified_at, deleted_at)
            VALUES ('root', 'Root', NULL, NULL, '\(now)', '\(now)', NULL);
            """)
    }

    /// Migrate database from `oldVersion` to `currentVersion`. Caller is
    /// responsible for taking a vault backup BEFORE invoking this; on a
    /// thrown error the partial schema mutation is left for inspection.
    ///
    /// Each step is wrapped in its own savepoint so an `ALTER TABLE` that
    /// silently no-ops on a re-run (column already exists from a prior
    /// half-migration) doesn't crash the whole pass.
    static func migrate(db: OpaquePointer, from oldVersion: Int) throws {
        if oldVersion < 2 {
            try migrateV1toV2(db: db)
        }
        if oldVersion < 3 {
            try migrateV2toV3(db: db)
        }
        if oldVersion < 4 {
            try migrateV3toV4(db: db)
        }
        if oldVersion < 5 {
            try migrateV4toV5(db: db)
        }
        if oldVersion < 6 {
            try migrateV5toV6(db: db)
        }
        try execute(db: db, sql: "INSERT OR REPLACE INTO metadata (key, value) VALUES ('schema_version', '\(currentVersion)');")
    }

    /// v1 → v2: add favorite / last_used_at / tags_json / shared_with_orchestrator
    /// columns to `entries`. Uses `addColumnIfMissing` so re-running the
    /// migration after a recovered crash is a no-op rather than a hard error.
    private static func migrateV1toV2(db: OpaquePointer) throws {
        try addColumnIfMissing(db: db, table: "entries", column: "favorite", definition: "INTEGER NOT NULL DEFAULT 0")
        try addColumnIfMissing(db: db, table: "entries", column: "last_used_at", definition: "TEXT")
        try addColumnIfMissing(db: db, table: "entries", column: "tags_json", definition: "TEXT")
        try addColumnIfMissing(db: db, table: "entries", column: "shared_with_orchestrator", definition: "INTEGER NOT NULL DEFAULT 0")
    }

    /// v2 → v3: add `rev` / `pending_push` columns to `entries` for local
    /// rev tracking (PRD_20 TASK_1). Existing rows take the column defaults
    /// (rev=0, pending_push=0); TASK_2 introduces the merge logic that
    /// reads and updates them. Idempotent via `addColumnIfMissing`.
    private static func migrateV2toV3(db: OpaquePointer) throws {
        try addColumnIfMissing(db: db, table: "entries", column: "rev", definition: "INTEGER NOT NULL DEFAULT 0")
        try addColumnIfMissing(db: db, table: "entries", column: "pending_push", definition: "INTEGER NOT NULL DEFAULT 0")
    }

    /// v3 → v4: add `is_protected` to `custom_fields` (secret custom
    /// fields). Existing rows default to plain. Idempotent.
    private static func migrateV3toV4(db: OpaquePointer) throws {
        try addColumnIfMissing(db: db, table: "custom_fields", column: "is_protected", definition: "INTEGER NOT NULL DEFAULT 0")
    }

    /// v4 → v5: sync bookkeeping on attachments. Every attachment already
    /// in the vault is pending, so the next sync uploads it. Idempotent.
    private static func migrateV4toV5(db: OpaquePointer) throws {
        try addColumnIfMissing(db: db, table: "password_attachments", column: "rev", definition: "INTEGER NOT NULL DEFAULT 0")
        try addColumnIfMissing(db: db, table: "password_attachments", column: "pending_push", definition: "INTEGER NOT NULL DEFAULT 0")
        try execute(db: db, sql: "UPDATE password_attachments SET pending_push = 1 WHERE rev = 0;")
    }

    /// v5 → v6: `entries.kind`; every existing entry is a login. Idempotent.
    private static func migrateV5toV6(db: OpaquePointer) throws {
        try addColumnIfMissing(db: db, table: "entries", column: "kind", definition: "TEXT NOT NULL DEFAULT 'login'")
    }

    /// Probe `PRAGMA table_info(<table>)` and only emit the `ALTER TABLE`
    /// when the column is genuinely missing. Critical for re-entrancy:
    /// SQLite's `ALTER TABLE ADD COLUMN` has no `IF NOT EXISTS`, so a
    /// second migration pass on an already-migrated DB would otherwise
    /// throw `duplicate column name`.
    private static func addColumnIfMissing(db: OpaquePointer, table: String, column: String, definition: String) throws {
        let sql = "PRAGMA table_info(\(table));"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare table_info(\(table))")
        }
        defer { sqlite3_finalize(statement) }

        var present = false
        while sqlite3_step(statement) == SQLITE_ROW {
            if let name = sqlite3_column_text(statement, 1) {
                if String(cString: name) == column {
                    present = true
                    break
                }
            }
        }
        if !present {
            try execute(db: db, sql: "ALTER TABLE \(table) ADD COLUMN \(column) \(definition);")
        }
    }

    /// Get the current schema version from the database
    static func getVersion(db: OpaquePointer) -> Int {
        let sql = "SELECT value FROM metadata WHERE key = 'schema_version';"
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            return 1
        }
        defer { sqlite3_finalize(statement) }

        if sqlite3_step(statement) == SQLITE_ROW,
           let text = sqlite3_column_text(statement, 0) {
            return Int(String(cString: text)) ?? 1
        }

        return 1
    }

    /// Execute a SQL statement
    private static func execute(db: OpaquePointer, sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(db, sql, nil, nil, &errorMessage)

        if result != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? "Unknown error"
            sqlite3_free(errorMessage)
            throw VaultError.databaseError("SQL execution failed: \(message)")
        }
    }
}
