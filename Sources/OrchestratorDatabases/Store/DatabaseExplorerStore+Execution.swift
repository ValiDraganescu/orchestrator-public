import Foundation
import CryptoKit
import OrchestratorCore

/// What the console ran: the exact text sent (after parameters were
/// turned into a prepared statement) and its result.
public struct ConsoleRunOutcome: Sendable {
    public var sentText: String
    public var run: QueryRun

    public init(sentText: String, run: QueryRun) {
        self.sentText = sentText
        self.run = run
    }
}

// OWNER: dbx-engine.
extension DatabaseExplorerStore {
    /// The server's types for a script's parameters (`:name` / `$n`), in
    /// `SQLScript.numbered` order: `PREPARE` + `pg_prepared_statements`.
    public func describeParameters(_ sql: String, on connectionID: UUID) async throws -> [QueryParameter] {
        let numbered = SQLScript.numbered(sql)
        guard !numbered.names.isEmpty else { return [] }
        let statement = try ParameterizedRun.single(numbered.sql)
        let s = try await session(connectionID, role: .background)
        let types = try await s.exclusive { try await ParameterizedRun.parameterTypes(of: statement, on: $0) }
        return numbered.names.enumerated().map { i, name in
            QueryParameter(name: name, type: types.flatMap { i < $0.count ? $0[i] : nil })
        }
    }

    /// Runs console SQL. With parameters, as a prepared statement
    /// (`PREPARE orc_<hash>(types) AS …` once per session, then
    /// `EXECUTE orc_<hash>(literals)`; nil value = NULL). No write guard
    /// here: the caller decides (approval first on `askEachTime`).
    /// Records the run in the console history.
    public func runConsole(_ sql: String, parameters: [String: String?], on connectionID: UUID, rowLimit: Int? = 500) async throws -> ConsoleRunOutcome {
        let numbered = SQLScript.numbered(sql)
        let started = Date()
        do {
            let outcome: ConsoleRunOutcome
            if numbered.names.isEmpty {
                outcome = ConsoleRunOutcome(sentText: sql, run: try await execute(sql, on: connectionID, role: .console, rowLimit: rowLimit))
            } else {
                let statements = SQLScript.split(sql)
                let s = try await session(connectionID, role: .console)
                outcome = try await s.exclusive {
                    try await ParameterizedRun.script(statements, parameters: parameters, rowLimit: rowLimit, on: $0, owner: s)
                }
            }
            recordHistory(sql, on: connectionID, durationMs: outcome.run.duration * 1000,
                          outcome: outcome.run.statements.last?.commandTag ?? "")
            return outcome
        } catch {
            let cancelled = (error as? ScriptFailure)?.error.sqlState == "57014"
            let message = (error as? ScriptFailure)?.error.message ?? error.localizedDescription
            recordHistory(sql, on: connectionID, durationMs: Date().timeIntervalSince(started) * 1000,
                          outcome: cancelled ? "cancelled" : "error: \(message)")
            throw error
        }
    }

    /// What a write would do: `BEGIN; <sql>; ROLLBACK` on the background
    /// session. Never throws for a failing statement: the failure is the
    /// summary's `error`.
    /// A script wrapped in its own `BEGIN … COMMIT` is dry-run without
    /// them (`DryRun.unwrapped`); other transaction control is refused.
    public func dryRun(_ sql: String, on connectionID: UUID) async throws -> DryRunSummary {
        let all = SQLScript.split(sql)
        guard let statements = DryRun.unwrapped(all) else {
            let control = all.first(where: DryRun.endsTransaction) ?? ""
            return DryRunSummary(statements: [], duration: 0,
                                 error: "A dry run can't hold transaction control (\(control.prefix(40))): it would end the transaction that is rolled back.")
        }
        let body = statements.count == all.count ? sql : statements.joined(separator: ";\n")
        let s = try await session(connectionID, role: .background)
        return try await s.exclusive { try await DryRun.run(body, statements: statements, on: $0) }
    }

    private func recordHistory(_ sql: String, on connectionID: UUID, durationMs: Double, outcome: String) {
        guard let repository, let projectID = connection(connectionID)?.projectID else { return }
        do {
            try repository.addHistory(projectID: projectID, connectionID: connectionID, sql: sql, durationMs: durationMs, outcome: outcome)
        } catch {
            Log.info("databases: console history: \(error.localizedDescription)")
        }
    }
}

/// A parameterized console run: one statement, prepared once per session.
enum ParameterizedRun {
    /// The one statement of a numbered script; PREPARE takes one.
    static func single(_ numberedSQL: String) throws -> String {
        let statements = SQLScript.split(numberedSQL)
        guard statements.count == 1 else {
            throw DatabaseClientError("Parameters work in a single statement; this script has \(statements.count).")
        }
        return statements[0]
    }

    /// A script with parameters, statement by statement in order inside
    /// one `exclusive`: each statement with parameters is numbered on its
    /// own and prepared + executed, the rest run as they are. A failure
    /// carries every earlier statement's result as its partial run.
    static func script(_ statements: [String], parameters: [String: String?], rowLimit: Int?,
                       on session: DatabaseSession, owner: DatabaseSession) async throws -> ConsoleRunOutcome {
        let started = Date()
        var sent: [String] = []
        var merged = QueryRun(statements: [], duration: 0, startedAt: started)
        func add(_ run: QueryRun) {
            merged.statements += run.statements
            merged.notices += run.notices
        }
        for statement in statements {
            let numbered = SQLScript.numbered(statement)
            do {
                if numbered.names.isEmpty {
                    sent.append(statement)
                    add(try await session.run(statement, rowLimit: rowLimit))
                } else {
                    let values = numbered.names.map { name in (parameters[name] ?? nil).map(SQLLiteral.quote) ?? "NULL" }
                    let outcome = try await run(numbered.sql, values: values, rowLimit: rowLimit, on: session, owner: owner)
                    sent.append(outcome.sentText)
                    add(outcome.run)
                }
            } catch let failure as ScriptFailure {
                add(failure.partial)
                merged.duration = Date().timeIntervalSince(started)
                throw ScriptFailure(error: failure.error, partial: merged)
            }
        }
        merged.duration = Date().timeIntervalSince(started)
        return ConsoleRunOutcome(sentText: sent.joined(separator: ";\n"), run: merged)
    }

    /// `orc_` + a stable hash of the numbered statement.
    static func preparedName(_ statement: String) -> String {
        "orc_" + SHA256.hash(data: Data(statement.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The server's type for each `$n` (`format_type`), nil when it can't
    /// say. Prepares under a throwaway name and deallocates it.
    static func parameterTypes(of statement: String, on session: DatabaseSession) async throws -> [String?]? {
        let name = "orc_probe_" + UUID().uuidString.prefix(8).lowercased()
        // A newline before `;`: the statement may end in a -- comment.
        let script = """
        PREPARE \(name) AS \(statement)
        ;
        SELECT pg_catalog.format_type(t.typ::oid, NULL) FROM pg_catalog.pg_prepared_statements p,
               unnest(p.parameter_types) WITH ORDINALITY AS t(typ, ord) WHERE p.name = '\(name)' ORDER BY t.ord;
        DEALLOCATE \(name)
        """
        do {
            let run = try await session.run(script, rowLimit: nil)
            return run.statements.count >= 2 ? run.statements[1].rows.map { $0.first ?? nil } : nil
        } catch let failure as ScriptFailure where !failure.partial.statements.isEmpty {
            // Prepared, but the catalog read failed: no types, and no leak.
            _ = try? await session.run("DEALLOCATE \(name)", rowLimit: nil)
            return nil
        }
    }

    /// PREPARE (when this session hasn't yet) + EXECUTE, inside the
    /// session's `exclusive`. `owner` is the session itself (the registry's
    /// key), `session` the exclusive view of it.
    static func run(_ statement: String, values: [String], rowLimit: Int?, on session: DatabaseSession, owner: DatabaseSession) async throws -> ConsoleRunOutcome {
        let name = preparedName(statement)
        var sent: [String] = []
        func prepare() async throws {
            let types = try await parameterTypes(of: statement, on: session)
            let typed = types.map { $0.allSatisfy { $0 != nil } && $0.count == values.count } ?? false
            let text = typed
                ? "PREPARE \(name)(\(types!.compactMap { $0 }.joined(separator: ", "))) AS \(statement)\n"
                : "PREPARE \(name) AS \(statement)\n"
            sent.append(text)
            do {
                _ = try await session.run(text, rowLimit: nil)
            } catch let failure as ScriptFailure where failure.error.sqlState == "42P05" {
                // Already there (prepared by an earlier run we lost track of).
            }
            PreparedStatements.shared.insert(name, for: owner)
        }
        if !PreparedStatements.shared.contains(name, for: owner) { try await prepare() }
        let execute = "EXECUTE \(name)(\(values.joined(separator: ", ")))"
        sent.append(execute)
        let run: QueryRun
        do {
            run = try await session.run(execute, rowLimit: rowLimit)
        } catch let failure as ScriptFailure where failure.error.sqlState == "26000" {
            // Gone (DISCARD ALL, DEALLOCATE): prepare again.
            PreparedStatements.shared.remove(name, for: owner)
            sent.removeLast()
            try await prepare()
            sent.append(execute)
            run = try await session.run(execute, rowLimit: rowLimit)
        }
        return ConsoleRunOutcome(sentText: sent.joined(separator: ";\n"), run: run)
    }
}

/// The prepared statement names each session holds, keyed weakly by the
/// session object so a closed one takes its names with it.
final class PreparedStatements: @unchecked Sendable {
    static let shared = PreparedStatements()

    private let lock = NSLock()
    private let table = NSMapTable<AnyObject, NSMutableSet>.weakToStrongObjects()

    func contains(_ name: String, for session: DatabaseSession) -> Bool {
        lock.withLock { table.object(forKey: session)?.contains(name) ?? false }
    }

    func insert(_ name: String, for session: DatabaseSession) {
        lock.withLock {
            if let set = table.object(forKey: session) { set.add(name) } else { table.setObject(NSMutableSet(object: name), forKey: session) }
        }
    }

    func remove(_ name: String, for session: DatabaseSession) {
        lock.withLock { table.object(forKey: session)?.remove(name) }
    }
}

/// A write's dry run: inside one transaction that is always rolled back.
enum DryRun {
    static let samplePoint = "orc_dry_run_sample"

    /// Statements that would end (or nest) the transaction the dry run
    /// relies on.
    static func endsTransaction(_ statement: String) -> Bool {
        let words = SQLScript.keywords(statement)
        guard let first = words.first else { return false }
        switch first {
        case "begin", "start", "commit", "end", "rollback", "abort", "savepoint", "release": return true
        case "prepare": return words.dropFirst().first == "transaction"
        default: return false
        }
    }

    /// The statements without the script's own transaction around all of
    /// them (`BEGIN` / `START TRANSACTION` first and `COMMIT` / `END` last),
    /// so the caller's transaction (rolled back for a dry run, committed
    /// for an approved run) holds them. nil when transaction control is
    /// left inside.
    static func unwrapped(_ statements: [String]) -> [String]? {
        var body = statements
        if let first = body.first.map(SQLScript.keywords)?.first, first == "begin" || first == "start",
           let last = body.last.map(SQLScript.keywords)?.first, last == "commit" || last == "end", body.count >= 2 {
            body = Array(body.dropFirst().dropLast())
        }
        return body.contains(where: endsTransaction) ? nil : body
    }

    /// `<statement> RETURNING *` for a lone UPDATE / DELETE without one.
    static func returningProbe(_ statements: [String]) -> String? {
        guard statements.count == 1 else { return nil }
        let words = SQLScript.keywords(statements[0])
        guard let first = words.first, first == "update" || first == "delete", !words.contains("returning") else { return nil }
        return statements[0] + "\nRETURNING *"
    }

    static func run(_ sql: String, statements: [String], on session: DatabaseSession) async throws -> DryRunSummary {
        _ = try await session.run("BEGIN", rowLimit: nil)
        var sample: StatementResult?
        // The sample first, behind a savepoint: once the real statement has
        // run, the rows a DELETE touched are gone.
        if let probe = returningProbe(statements), (try? await session.run("SAVEPOINT \(samplePoint)", rowLimit: nil)) != nil {
            sample = (try? await session.run(probe, rowLimit: 5))?.statements.last
            _ = try? await session.run("ROLLBACK TO SAVEPOINT \(samplePoint)", rowLimit: nil)
        }
        let summary: DryRunSummary
        do {
            let run = try await session.run(sql, rowLimit: 0)
            summary = DryRunSummary(statements: run.statements.map(statement), sample: sample, notices: run.notices, duration: run.duration)
        } catch let failure as ScriptFailure {
            summary = DryRunSummary(statements: failure.partial.statements.map(statement), sample: sample, notices: failure.partial.notices,
                                    duration: failure.partial.duration, error: failure.error.errorDescription)
        } catch {
            _ = try? await session.run("ROLLBACK", rowLimit: nil)
            throw error
        }
        _ = try? await session.run("ROLLBACK", rowLimit: nil)
        return summary
    }

    private static func statement(_ result: StatementResult) -> DryRunSummary.Statement {
        DryRunSummary.Statement(commandTag: result.commandTag, affectedRows: result.affectedRows)
    }
}
