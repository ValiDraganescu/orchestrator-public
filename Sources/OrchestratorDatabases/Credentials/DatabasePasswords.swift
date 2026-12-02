import Foundation
import Security
import OrchestratorCore

/// Resolves a connection's password from its `PasswordSource`. Called off
/// main (Keychain reads are synchronous). Passwords never touch
/// `databases.sqlite`, logs or MCP results.
public enum DatabasePasswords {
    static let service = "com.orchestrator.database-password"

    public static func resolve(_ connection: DatabaseConnection) throws -> String? {
        switch connection.passwordSource {
        case .none:
            return nil
        case .keychain:
            return keychainPassword(connectionID: connection.id)
        case .envSet(let setID, let variable):
            guard let value = EnvSetVault.vars(setID).first(where: { $0.name == variable })?.value else {
                throw DatabaseClientError("Env set variable \(variable) is not set.")
            }
            return passwordFromURLIfNeeded(value)
        case .pgpass:
            return PGPass.password(host: connection.host, port: connection.port, database: connection.database, user: connection.user)
        }
    }

    /// An env set variable may hold a whole `postgres://user:pass@…` URL
    /// (`DATABASE_URL`); then the password is the URL's.
    static func passwordFromURLIfNeeded(_ value: String) -> String {
        guard value.hasPrefix("postgres://") || value.hasPrefix("postgresql://"),
              let url = URLComponents(string: value), let password = url.password else { return value }
        return password.removingPercentEncoding ?? password
    }

    // MARK: - Keychain (one item per connection)

    private static func query(_ connectionID: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: connectionID.uuidString,
        ]
    }

    public static func keychainPassword(connectionID: UUID) -> String? {
        var q = query(connectionID)
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public static func setKeychainPassword(_ password: String, connectionID: UUID, label: String) -> Bool {
        let attrs: [String: Any] = [kSecValueData as String: Data(password.utf8), kSecAttrLabel as String: label]
        let status = SecItemUpdate(query(connectionID) as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = query(connectionID)
        add.merge(attrs) { _, new in new }
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    public static func deleteKeychainPassword(connectionID: UUID) {
        SecItemDelete(query(connectionID) as CFDictionary)
    }
}

/// `~/.pgpass` (or `$PGPASSFILE`): `hostname:port:database:username:password`
/// lines, `*` matching anything, `\:` and `\\` escaped, first match wins.
public enum PGPass {
    public static func password(host: String, port: Int, database: String, user: String, file: String? = nil) -> String? {
        let path = file ?? ProcessInfo.processInfo.environment["PGPASSFILE"]
            ?? (NSHomeDirectory() as NSString).appendingPathComponent(".pgpass")
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return match(text, host: host, port: port, database: database, user: user)
    }

    static func match(_ text: String, host: String, port: Int, database: String, user: String) -> String? {
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("#") || line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            let fields = splitFields(line)
            guard fields.count == 5 else { continue }
            let hostOK = fields[0] == "*" || fields[0] == host || (fields[0] == "localhost" && host == "127.0.0.1")
            if hostOK, fields[1] == "*" || fields[1] == String(port), fields[2] == "*" || fields[2] == database,
               fields[3] == "*" || fields[3] == user {
                return fields[4]
            }
        }
        return nil
    }

    private static func splitFields(_ line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var escaped = false
        for c in line {
            if escaped { current.append(c); escaped = false; continue }
            if c == "\\" { escaped = true; continue }
            if c == ":" && fields.count < 4 { fields.append(current); current = ""; continue }
            current.append(c)
        }
        fields.append(current)
        return fields
    }
}
