import Foundation
import OrchestratorCore
import OrchestratorShared

// `db_connection_add`: an agent adds a connection to a project (theirs by
// default, another by `project`): where the server is, how to reach it
// (SSL, SSH tunnel), what it is (environment). Never how to log in: the
// connection is stored `awaitingAuthentication`, nothing connects through
// it, and the operator picks the password source in the connection sheet.
// Write policy and agent access are the environment's defaults (prod:
// read-only, agents read); only the operator changes them.
extension DatabaseControlHandlers {
    /// Arguments that would carry a secret. Refused outright, never stored.
    static let secretKeys: Set<String> = ["password", "url", "database_url", "connection_string", "pgpassword"]

    @MainActor
    static func connectionAdd(_ req: Request, _ ctx: CommandContext, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) async throws -> AnyCodable? {
        let args = req.args ?? [:]
        if let key = args.keys.first(where: { secretKeys.contains($0.lowercased()) }) {
            throw CommandError("`\(key)` refused: agents never pass credentials. Leave authentication out; the operator sets it up in the Databases tool window.")
        }
        let projectID = try targetProject(args, ctx, hooks: hooks)
        let name = try required(args, "name")
        if store.connections(of: projectID).contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            throw CommandError("the project already has a connection named \(name) (db_connections lists them)")
        }
        let envText = try required(args, "environment").lowercased()
        guard let environment = DatabaseEnvironment(rawValue: envText == "production" ? "prod" : envText) else {
            throw CommandError("environment must be local, staging or prod (got \(envText))")
        }
        let port = try portArg(args["port"], "port") ?? 5432
        var sslMode = SSLMode.prefer
        if let text = string(args, "ssl_mode") {
            guard let mode = SSLMode(rawValue: text.lowercased()) else {
                throw CommandError("ssl_mode must be one of \(SSLMode.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            sslMode = mode
        }
        let tunnel = try tunnelArg(args["ssh_tunnel"])
        let schemas = ((args["schemas"]?.value as? [Any]) ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let origin = origin(ctx, targetProject: projectID, store: store, hooks: hooks)
        let conn = DatabaseConnection(
            projectID: projectID, name: name, environment: environment, host: try required(args, "host"), port: port,
            database: try required(args, "database"), user: try required(args, "user"), passwordSource: .none,
            sslMode: sslMode, sshTunnel: tunnel, schemas: schemas, awaitingAuthentication: origin)
        store.save(conn)
        var out = connectionDict(conn, store: store)
        out["project"] = store.projectName(projectID) ?? projectID.uuidString
        out["message"] = "Added \(conn.name) to the Databases tool window. It waits for the operator to set up its authentication (where the password comes from); every db_* call on it is refused until then. Tell the operator it is there."
        return AnyCodable(out)
    }

    static func portArg(_ value: AnyCodable?, _ key: String) throws -> Int? {
        guard let value else { return nil }
        guard let port = intArg(value), (1...65535).contains(port) else { throw CommandError("\(key) must be a port number (1–65535)") }
        return port
    }

    /// `{host, port?, user?, identity_file?}`: the bastion, and the key on
    /// this Mac (a path, never the key itself).
    static func tunnelArg(_ value: AnyCodable?) throws -> SSHTunnel? {
        guard let value else { return nil }
        guard let raw = value.dict else { throw CommandError("ssh_tunnel must be an object {host, port?, user?, identity_file?}") }
        let dict = raw.mapValues { AnyCodable($0) }
        guard let host = string(dict, "host") else { throw CommandError("ssh_tunnel.host required") }
        let identity = string(dict, "identity_file")
        if let identity, identity.contains("PRIVATE KEY") {
            throw CommandError("ssh_tunnel.identity_file is a path to the key on this Mac, never the key itself")
        }
        return SSHTunnel(host: host, port: try portArg(dict["port"], "ssh_tunnel.port") ?? 22, user: string(dict, "user"),
                         identityFile: identity.map { ($0 as NSString).expandingTildeInPath })
    }
}
