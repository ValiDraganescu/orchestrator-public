import Foundation

/// The real connector: Postgres wire protocol over SwiftNIO (+ NIOSSL),
/// through an SSH tunnel when the connection has one.
///
/// Connect = tunnel (optional) → TCP → SSLRequest per `sslmode` → startup
/// (protocol 3.0, `application_name=Orchestrator`, UTF8) → auth (trust,
/// cleartext, MD5, SCRAM-SHA-256) → ReadyForQuery → `SHOW
/// server_version_num` (+ `SET default_transaction_read_only = on` for a
/// read-only connection).
public struct PostgresConnector: DatabaseConnector {
    public init() {}

    public func connect(_ connection: DatabaseConnection, password: String?) async throws -> DatabaseSession {
        var host = connection.host
        var port = connection.port
        var tunnel: SSHTunnelProcess?
        if let ssh = connection.sshTunnel {
            let started = try await SSHTunnelProcess.start(ssh, to: connection.host, port: connection.port, connectionID: connection.id)
            tunnel = started
            host = "127.0.0.1"
            port = started.localPort
        }
        do {
            let wire = try await WireChannel.connect(host: host, port: port)
            do {
                try await Self.negotiateTLS(wire, mode: connection.sslMode, serverHostname: connection.host)
                let info = try await Self.startup(wire, user: connection.user, database: connection.database,
                                                  password: password, host: host, port: port)
                let session = PostgresSession(wire: wire, info: info, tunnel: tunnel)
                try await session.prepare(readOnly: connection.writes == .readOnly)
                return session
            } catch {
                wire.close()
                throw error
            }
        } catch {
            tunnel?.stop()
            throw error
        }
    }

    // MARK: - TLS

    static func negotiateTLS(_ wire: WireChannel, mode: SSLMode, serverHostname: String) async throws {
        guard mode != .disable else { return }
        try await wire.send(FrontendMessage.sslRequest())
        switch try await wire.readByte() {
        case UInt8(ascii: "S"):
            // Anything already behind the `S` was not encrypted: refuse it
            // (CVE-2021-23222).
            guard !wire.hasBufferedBytes else {
                throw DatabaseClientError("The server sent unencrypted data after agreeing to TLS.")
            }
            try await wire.startTLS(mode: mode, serverHostname: serverHostname)
        case UInt8(ascii: "N"):
            guard mode == .prefer else {
                throw DatabaseClientError("The server does not accept TLS connections, and this connection's SSL mode is \(mode.rawValue). Set it to prefer or disable to connect without TLS.")
            }
        case UInt8(ascii: "E"):
            throw DatabaseClientError("The server refused the TLS request (a server older than 7.0?).")
        case let other:
            throw DatabaseClientError("Unexpected answer to the TLS request (\(other)).")
        }
    }

    // MARK: - Startup + auth

    static func startup(_ wire: WireChannel, user: String, database: String, password: String?, host: String, port: Int) async throws -> BackendInfo {
        try await wire.send(FrontendMessage.startup(user: user, database: database))
        var info = BackendInfo(serverVersion: "", host: host, port: port)
        var scram: SCRAMClient?
        func needPassword() throws -> String {
            guard let password else {
                throw DatabaseClientError("The server asks for a password for \(user), and none is set for this connection.")
            }
            return password
        }
        while true {
            switch try await wire.next() {
            case .authentication(let auth):
                switch auth {
                case .ok:
                    break
                case .cleartextPassword:
                    try await wire.send(FrontendMessage.password(try needPassword()))
                case .md5Password(let salt):
                    try await wire.send(FrontendMessage.password(MD5Password.response(user: user, password: try needPassword(), salt: salt)))
                case .sasl(let mechanisms):
                    guard mechanisms.contains("SCRAM-SHA-256") else {
                        throw DatabaseClientError("The server offers SASL \(mechanisms.joined(separator: ", ")) only; Orchestrator speaks SCRAM-SHA-256.")
                    }
                    var client = SCRAMClient(password: try needPassword())
                    let first = client.clientFirstMessage()
                    scram = client
                    try await wire.send(FrontendMessage.saslInitialResponse(mechanism: "SCRAM-SHA-256", data: Array(first.utf8)))
                case .saslContinue(let data):
                    guard var client = scram else { throw DatabaseClientError("SCRAM: the server continued an exchange we never started.") }
                    let final = try mapSCRAM { try client.clientFinalMessage(serverFirst: String(decoding: data, as: UTF8.self)) }
                    scram = client
                    try await wire.send(FrontendMessage.saslResponse(Array(final.utf8)))
                case .saslFinal(let data):
                    guard let client = scram else { throw DatabaseClientError("SCRAM: the server finished an exchange we never started.") }
                    try mapSCRAM { try client.verify(serverFinal: String(decoding: data, as: UTF8.self)) }
                case .unsupported(let code):
                    let name = [2: "Kerberos V5", 7: "GSSAPI", 9: "SSPI"][Int(code)] ?? "method \(code)"
                    throw DatabaseClientError("The server asks for \(name) authentication, which Orchestrator does not support.")
                }
            case .parameterStatus(let name, let value):
                if name == "server_version" {
                    info.serverVersion = value.split(separator: " ").first.map(String.init) ?? value
                }
            case .backendKeyData(let pid, let key):
                info.processID = pid
                info.secretKey = key
            case .error(let fields):
                // Wrong password, unknown database, no pg_hba entry: the
                // server's own words.
                throw DatabaseServerError(fields: fields)
            case .readyForQuery:
                return info
            default:
                break
            }
        }
    }

    private static func mapSCRAM<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as SCRAMClient.Failure {
            throw DatabaseClientError(error.description)
        }
    }
}
