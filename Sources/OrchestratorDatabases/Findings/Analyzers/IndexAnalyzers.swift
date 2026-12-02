import Foundation

/// Findings about indexes.
///
/// - `indexes/unused/<schema.index>` (capture): no scan in a window of at
///   least 20 h, on a primary (never from a replica alone: statistics are
///   per server, and a replica's traffic says nothing about the primary's).
///   Unique, primary-key and constraint indexes are left out (they enforce
///   something), invalid ones too. Medium from 10 MB, else low.
/// - `indexes/duplicate/<schema.index>` (structural): the same definition
///   as another index of the table (medium), or its key columns a leading
///   prefix of another btree's (low). Never a unique / constraint index.
/// - `indexes/missing-fk/<schema.table>(<columns>)` (structural): a
///   foreign key whose columns lead no index of the referencing table.
///   Tables under 1,000 rows are left alone; medium from 1M rows, else low.
enum IndexAnalyzers {
    static let unusedMinimumWindow: TimeInterval = 20 * 3_600

    // MARK: - Unused

    static func unused(_ input: FindingsInput) -> [DatabaseFinding] {
        guard let window = input.window, window.covered >= unusedMinimumWindow,
              let profile = input.profile, !profile.isReplica, let catalog = input.catalog else { return [] }
        return window.indexes.compactMap { delta in
            guard delta.idxScan == 0, let index = catalog.index(delta.schema, delta.name),
                  index.isValid, !index.isUnique, !index.isPrimary, !index.backsConstraint else { return nil }
            let size = input.indexStat(delta.schema, delta.name)?.sizeBytes ?? index.sizeBytes
            let qualifiedTable = FindingText.qualified(index.schema, index.table)
            let rows = input.table(index.schema, index.table)?.liveTuples ?? 0
            let span = FindingText.window(window.covered)
            var evidence = "\(index.name) \(index.columnList) on \(qualifiedTable) was not scanned once in the \(span) capture "
                + "(\(window.readings) readings), but every write to \(index.table) that touches its columns keeps it up to date."
            if window.restarted || window.statsReset {
                evidence += " The statistics were reset or the server restarted during the window; the counts since then were used."
            }
            return input.finding(
                "indexes/unused/\(index.schema).\(index.name)", size >= 10 * 1_048_576 ? .medium : .low, .indexes,
                title: "Unused index \(index.name)",
                summary: "\(qualifiedTable) · 0 scans in \(span) · \(FindingText.bytes(size))",
                stats: [.init("Scans (\(span))", "0"),
                        .init("Size", FindingText.bytes(size)),
                        .init("Method", index.method),
                        .init("Table rows", FindingText.compact(rows))],
                evidence: evidence,
                direction: "Confirm nothing relies on it before anyone drops it: search the code and the saved queries for filters, joins "
                    + "or sorts on \(index.columnList). Jobs that run less often than this window (monthly reports) don't show here, "
                    + "and a replica with different traffic can still use it: check each replica's pg_stat_user_indexes too.",
                checkSQL: "SELECT idx_scan, pg_size_pretty(pg_relation_size(indexrelid))\n  FROM pg_stat_user_indexes\n WHERE schemaname = "
                    + "\(FindingText.literal(index.schema)) AND indexrelname = \(FindingText.literal(index.name));\n\n"
                    + "SELECT stats_reset FROM pg_stat_database WHERE datname = current_database();")
        }
    }

    // MARK: - Duplicates and prefixes

    static func duplicates(_ input: FindingsInput) -> [DatabaseFinding] {
        guard let catalog = input.catalog else { return [] }
        var out: [DatabaseFinding] = []
        var flagged = Set<String>()
        let byTable = Dictionary(grouping: catalog.indexes.filter(\.isValid), by: { "\($0.schema).\($0.table)" })
        for key in byTable.keys.sorted() {
            let indexes = byTable[key, default: []].sorted { $0.name < $1.name }
            for index in indexes where !index.isUnique && !index.isPrimary && !index.backsConstraint && !flagged.contains(index.name) {
                let others = indexes.filter { $0.name != index.name }
                // An exact duplicate: flag the later name of two plain ones,
                // or the plain one beside a unique / constraint one.
                if let twin = others.first(where: { sameDefinition($0, index) && ($0.isUnique || $0.backsConstraint || $0.name < index.name) }) {
                    flagged.insert(index.name)
                    out.append(duplicateFinding(input, index, coveredBy: twin, exact: true))
                } else if index.method == "btree", index.predicate == nil, !index.columns.contains(where: { $0 == nil }),
                          let wider = others.first(where: { isPrefix(index, of: $0) }) {
                    flagged.insert(index.name)
                    out.append(duplicateFinding(input, index, coveredBy: wider, exact: false))
                }
            }
        }
        return out
    }

    /// Same table, method, key columns, predicate and definition (name aside).
    static func sameDefinition(_ a: CatalogSnapshot.Index, _ b: CatalogSnapshot.Index) -> Bool {
        a.method == b.method && a.columns == b.columns && a.predicate == b.predicate
            && strippedDefinition(a) == strippedDefinition(b)
    }

    /// `CREATE [UNIQUE] INDEX name ON …` without the name and UNIQUE.
    private static func strippedDefinition(_ i: CatalogSnapshot.Index) -> String {
        guard let on = i.definition.range(of: " ON ") else { return i.definition }
        return String(i.definition[on.lowerBound...])
    }

    /// `a`'s key columns are a strict leading prefix of `b`'s (both plain
    /// btree columns, `b` not partial).
    static func isPrefix(_ a: CatalogSnapshot.Index, of b: CatalogSnapshot.Index) -> Bool {
        b.method == "btree" && b.predicate == nil && b.columns.count > a.columns.count
            && Array(b.columns.prefix(a.columns.count)) == a.columns
    }

    private static func duplicateFinding(_ input: FindingsInput, _ index: CatalogSnapshot.Index, coveredBy other: CatalogSnapshot.Index,
                                         exact: Bool) -> DatabaseFinding {
        let stat = input.indexStat(index.schema, index.name)
        let size = stat?.sizeBytes ?? index.sizeBytes
        let scans = stat.map { FindingText.count($0.idxScan) } ?? "unknown"
        let qualifiedTable = FindingText.qualified(index.schema, index.table)
        let evidence = exact
            ? "\(index.name) and \(other.name) are the same index on \(qualifiedTable) \(index.columnList): every write keeps both up to date and the planner only needs one."
            : "\(index.name) \(index.columnList) is a leading prefix of \(other.name) \(other.columnList). The planner can use the wider index for the same lookups."
        let direction = exact
            ? "Check which of the two the code, migrations and constraints refer to by name before anyone removes the other."
            : "Check whether the narrow one is kept on purpose (it is smaller and hotter in cache, and cheaper for lookups on \(index.columns.compactMap { $0 }.joined(separator: ", ")) alone)."
        return input.finding(
            "indexes/duplicate/\(index.schema).\(index.name)", exact ? .medium : .low, .indexes,
            title: "Duplicate index \(index.name)",
            summary: exact ? "the same definition as \(other.name)" : "a prefix of \(other.name)",
            stats: [.init("Size", FindingText.bytes(size)),
                    .init("Scans (since reset)", scans),
                    .init("Covered by", other.name),
                    .init("Columns", index.columnList)],
            evidence: evidence, direction: direction,
            checkSQL: "SELECT indexrelid::regclass, pg_get_indexdef(indexrelid)\n  FROM pg_index\n WHERE indrelid = \(FindingText.literal(qualifiedTable))::regclass;")
    }

    // MARK: - Foreign keys without an index

    static func missingForeignKeyIndexes(_ input: FindingsInput) -> [DatabaseFinding] {
        guard let catalog = input.catalog else { return [] }
        return catalog.foreignKeys.sorted { ($0.schema, $0.table, $0.name) < ($1.schema, $1.table, $1.name) }.compactMap { fk in
            guard !fk.columns.isEmpty else { return nil }
            let rows = input.table(fk.schema, fk.table)?.liveTuples ?? 0
            guard rows >= FindingsAnalysis.smallTableRows else { return nil }
            let wanted = Set(fk.columns)
            let covered = catalog.indexes(on: fk.schema, fk.table).contains { index in
                index.isValid && index.predicate == nil && index.columns.count >= fk.columns.count
                    && Set(index.columns.prefix(fk.columns.count).compactMap { $0 }) == wanted
            }
            guard !covered else { return nil }
            let qualified = FindingText.qualified(fk.schema, fk.table)
            let cols = fk.columns.joined(separator: ", ")
            let seqScans = input.window?.table(fk.schema, fk.table)?.seqScan ?? input.table(fk.schema, fk.table)?.seqScan
            return input.finding(
                "indexes/missing-fk/\(qualified)(\(cols))", rows >= 1_000_000 ? .medium : .low, .indexes,
                title: "Foreign key \(fk.table).\(cols) has no index",
                summary: "deleting a row of \(fk.referencedTable) scans \(fk.table)",
                stats: [.init("\(fk.table) rows", FindingText.compact(rows)),
                        .init("References", fk.referencedTable),
                        .init(input.window == nil ? "Seq scans (since reset)" : "Seq scans (window)", seqScans.map(FindingText.compact) ?? "unknown"),
                        .init("Index", "none")],
                evidence: "\(qualified).\(cols) references \(fk.referencedTable) (\(fk.name)) but no index on \(fk.table) starts with "
                    + "\(cols), so each delete or key update on \(fk.referencedTable) scans \(fk.table) (\(FindingText.compact(rows)) rows) "
                    + "to check the constraint, and joins from \(fk.referencedTable) to \(fk.table) can't use an index.",
                direction: "An index on \(qualified) led by \(cols) is the usual answer. Check how often rows of \(fk.referencedTable) are "
                    + "deleted or have their key changed, and whether the code joins on it: if neither, this matters less.",
                checkSQL: "SELECT conname, pg_get_constraintdef(oid)\n  FROM pg_constraint\n WHERE conrelid = \(FindingText.literal(qualified))::regclass AND contype = 'f';\n\n"
                    + "SELECT indexrelid::regclass, pg_get_indexdef(indexrelid)\n  FROM pg_index\n WHERE indrelid = \(FindingText.literal(qualified))::regclass;")
        }
    }
}
