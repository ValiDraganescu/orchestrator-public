import Foundation

// The `security.sqlite` schema (spec §5, v1). Column lists are shared with
// the row readers in `SecurityDatabase` / `SecurityDatabase+Scopes`, so the
// read index of a column is its position here.

extension SecurityDatabase {
    enum Schema {
        static let recordColumns = "cve_id, state, assigner, published_at, updated_at, title, summary, severity, cvss_score, cvss_vector, ssvc_exploitation, ssvc_automatable, solutions, workarounds, references_json, kev_added_at, kev_due_at, kev_ransomware, epss, epss_percentile, seen_at"
        static let affectedColumns = "cve_id, ecosystem, package, purl, vendor, product, versions_json, ranges_json, fixed_versions, source"
        static let inventoryColumns = "project_id, checkout_path, lockfile, ecosystem, name, version, direct, dep_path, scanned_at"
        static let findingColumns = "id, project_id, checkout_path, vuln_id, cve_id, ecosystem, package, installed, source, dep_path, direct, possible, fixed, fix_source, status, agent_session, ignore_reason, review_at, first_seen_at, last_seen_at, closed_at, mitigation, pr_url"
        static let fieldReportColumns = "cve_id, created_at, effort, cost_usd, duration_ms, x_posts, report_json, text, grok_session_id, run_folder, record_updated_at"

        /// Statements that take a database from version `key` to `key + 1`,
        /// run after `currentStatements` inside the migration transaction.
        static let migrations: [Int: [String]] = [
            // v2: the mitigation note (`FindingStatus.mitigated`).
            1: ["ALTER TABLE findings ADD COLUMN mitigation TEXT;"],
            // v3: the fix agent's pull request (`Finding.prURL`); `main_heads`
            // comes from `currentStatements`.
            2: ["ALTER TABLE findings ADD COLUMN pr_url TEXT;"],
            // v4: drop the duplicate `affected` rows the OSV path wrote (one
            // copy of an advisory's entries per inventory row it hit).
            3: ["DELETE FROM affected WHERE rowid NOT IN (SELECT min(rowid) FROM affected "
                + "GROUP BY cve_id, ecosystem, package, purl, vendor, product, versions_json, ranges_json, fixed_versions, source);"],
            // v5: `package_releases` (the outdated-dependency check) comes
            // from `currentStatements`; nothing to change in place.
            4: [],
        ]

        static let currentStatements: [String] = [
            """
            CREATE TABLE IF NOT EXISTS schema_meta (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                version INTEGER NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS records (
                cve_id TEXT PRIMARY KEY,
                state TEXT NOT NULL DEFAULT 'PUBLISHED',
                assigner TEXT,
                published_at REAL,
                updated_at REAL,
                title TEXT NOT NULL DEFAULT '',
                summary TEXT NOT NULL DEFAULT '',
                severity INTEGER,
                cvss_score REAL,
                cvss_vector TEXT,
                ssvc_exploitation TEXT,
                ssvc_automatable TEXT,
                kev_added_at REAL,
                kev_due_at REAL,
                kev_ransomware INTEGER NOT NULL DEFAULT 0,
                epss REAL,
                epss_percentile REAL,
                solutions TEXT,
                workarounds TEXT,
                references_json TEXT NOT NULL DEFAULT '[]',
                has_fix_signal INTEGER NOT NULL DEFAULT 0,
                raw_json BLOB,
                seen_at REAL NOT NULL,
                upserted_at REAL NOT NULL,
                nvd_checked_at REAL
            );
            """,
            "CREATE INDEX IF NOT EXISTS records_updated ON records(updated_at);",
            "CREATE INDEX IF NOT EXISTS records_upserted ON records(upserted_at);",
            "CREATE INDEX IF NOT EXISTS records_kev ON records(kev_added_at);",
            """
            CREATE TABLE IF NOT EXISTS affected (
                cve_id TEXT NOT NULL REFERENCES records(cve_id) ON DELETE CASCADE,
                ecosystem TEXT,
                package TEXT,
                purl TEXT,
                vendor TEXT,
                product TEXT,
                versions_json TEXT NOT NULL DEFAULT '[]',
                ranges_json TEXT NOT NULL DEFAULT '[]',
                fixed_versions TEXT NOT NULL DEFAULT '',
                source TEXT NOT NULL
            );
            """,
            "CREATE INDEX IF NOT EXISTS affected_cve ON affected(cve_id);",
            "CREATE INDEX IF NOT EXISTS affected_package ON affected(package COLLATE NOCASE);",
            "CREATE INDEX IF NOT EXISTS affected_product ON affected(product COLLATE NOCASE);",
            """
            CREATE TABLE IF NOT EXISTS advisories (
                id TEXT PRIMARY KEY,
                aliases TEXT NOT NULL DEFAULT '',
                modified_at REAL,
                summary TEXT NOT NULL DEFAULT '',
                raw_json BLOB
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS inventory (
                project_id TEXT NOT NULL,
                checkout_path TEXT NOT NULL,
                lockfile TEXT NOT NULL,
                ecosystem TEXT NOT NULL,
                name TEXT NOT NULL,
                version TEXT NOT NULL,
                direct INTEGER NOT NULL DEFAULT 0,
                dep_path TEXT,
                scanned_at REAL NOT NULL,
                UNIQUE (project_id, checkout_path, lockfile, ecosystem, name, version)
            );
            """,
            "CREATE INDEX IF NOT EXISTS inventory_name ON inventory(ecosystem, name);",
            """
            CREATE TABLE IF NOT EXISTS findings (
                id TEXT PRIMARY KEY,
                project_id TEXT NOT NULL,
                checkout_path TEXT NOT NULL,
                vuln_id TEXT NOT NULL,
                cve_id TEXT,
                ecosystem TEXT NOT NULL,
                package TEXT NOT NULL,
                installed TEXT NOT NULL,
                source TEXT NOT NULL DEFAULT '',
                dep_path TEXT,
                direct INTEGER NOT NULL DEFAULT 0,
                possible INTEGER NOT NULL DEFAULT 0,
                fixed TEXT,
                fix_source TEXT NOT NULL DEFAULT 'none',
                status TEXT NOT NULL DEFAULT 'open',
                agent_session TEXT,
                ignore_reason TEXT,
                review_at REAL,
                first_seen_at REAL NOT NULL,
                last_seen_at REAL NOT NULL,
                closed_at REAL,
                mitigation TEXT,
                pr_url TEXT
            );
            """,
            "CREATE INDEX IF NOT EXISTS findings_scope ON findings(project_id, checkout_path, status);",
            "CREATE INDEX IF NOT EXISTS findings_cve ON findings(cve_id);",
            """
            CREATE TABLE IF NOT EXISTS field_reports (
                cve_id TEXT PRIMARY KEY,
                created_at REAL NOT NULL,
                effort TEXT NOT NULL DEFAULT 'low',
                cost_usd REAL,
                duration_ms INTEGER,
                x_posts INTEGER NOT NULL DEFAULT 0,
                report_json TEXT,
                text TEXT NOT NULL DEFAULT '',
                grok_session_id TEXT,
                run_folder TEXT,
                record_updated_at REAL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS field_report_costs (
                cve_id TEXT NOT NULL,
                created_at REAL NOT NULL,
                cost_usd REAL NOT NULL DEFAULT 0
            );
            """,
            "CREATE INDEX IF NOT EXISTS field_report_costs_at ON field_report_costs(created_at);",
            """
            CREATE TABLE IF NOT EXISTS matcher_meta (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                rechecked_revision INTEGER NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS feed_state (
                source TEXT PRIMARY KEY,
                cursor TEXT,
                etag TEXT,
                last_ok_at REAL,
                last_error TEXT,
                next_due_at REAL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS alerts_sent (
                project_id TEXT NOT NULL,
                vuln_id TEXT NOT NULL,
                level TEXT NOT NULL,
                sent_at REAL NOT NULL,
                PRIMARY KEY (project_id, vuln_id, level)
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS watchlist (
                term TEXT PRIMARY KEY,
                added_at REAL NOT NULL
            );
            """,
            // The last scan of a scope: which sources it read (the
            // "Lockfiles scanned" panel) and what went wrong per file (the
            // Doctor's lockfile check). Replaced on every scan.
            """
            CREATE TABLE IF NOT EXISTS scan_sources (
                project_id TEXT NOT NULL,
                checkout_path TEXT NOT NULL,
                source TEXT NOT NULL,
                kind TEXT NOT NULL DEFAULT '',
                item_count INTEGER NOT NULL DEFAULT 0,
                scanned_at REAL NOT NULL,
                PRIMARY KEY (project_id, checkout_path, source)
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS inventory_problems (
                project_id TEXT NOT NULL,
                checkout_path TEXT NOT NULL,
                source TEXT NOT NULL,
                message TEXT NOT NULL,
                scanned_at REAL NOT NULL
            );
            """,
            "CREATE INDEX IF NOT EXISTS inventory_problems_scope ON inventory_problems(project_id, checkout_path);",
            // Each project's main branch: the ref its report is read from,
            // the commit last fetched and the commit last scanned (a sync
            // rescans only when they differ).
            """
            CREATE TABLE IF NOT EXISTS main_heads (
                project_id TEXT PRIMARY KEY,
                branch TEXT NOT NULL,
                ref TEXT NOT NULL,
                remote TEXT,
                sha TEXT,
                scanned_sha TEXT,
                fetched_at REAL,
                scanned_at REAL,
                error TEXT
            );
            """,
            // The newest stable release of each tracked package, as its
            // registry last answered (`Outdated/`): shared by every project,
            // refreshed by the `releases` pass. `latest` nil = the read failed.
            """
            CREATE TABLE IF NOT EXISTS package_releases (
                ecosystem TEXT NOT NULL,
                name TEXT NOT NULL,
                latest TEXT,
                published_at REAL,
                moved_to TEXT,
                checked_at REAL NOT NULL,
                error TEXT,
                PRIMARY KEY (ecosystem, name)
            );
            """,
        ]
    }
}
