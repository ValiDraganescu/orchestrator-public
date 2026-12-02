import Foundation

/// A named set of environment variables for one project (`local`, `stage`,
/// `prod`, …). Only the id and name live in `state.json`
/// (`PersistedRootV5.envSets`); the variables themselves are in the
/// Keychain (`EnvSetVault`), keyed by `id`.
public struct EnvSet: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }

    /// Variables a set can never override: they wire a shell to its
    /// project's control socket and identify the terminal to `orc`.
    public static let reservedNames: Set<String> = [
        "ORCHESTRATOR_SOCKET", "ORCHESTRATOR_SESSION_ID",
        "ORCHESTRATOR_PARENT_SESSION_ID", "ORCHESTRATOR_BIN",
    ]

    /// A POSIX-portable variable name: a letter or `_`, then letters,
    /// digits and `_`.
    public static func isValidName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first,
              first == "_" || (first.isASCII && CharacterSet.letters.contains(first)) else { return false }
        return name.unicodeScalars.allSatisfy {
            $0 == "_" || ($0.isASCII && CharacterSet.alphanumerics.contains($0))
        }
    }
}

/// One variable of a set. `id` is UI identity only (not encoded). A
/// variable with a `link` takes its value from a Passwords entry shared
/// with the project: `value` is the copy made the last time the vault was
/// unlocked (`TerminalStore.refreshVaultLinkedVars`), empty until then.
public struct EnvVar: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    public var value: String
    public var link: EnvVarLink?

    public init(name: String, value: String, link: EnvVarLink? = nil) {
        self.name = name
        self.value = value
        self.link = link
    }

    private enum CodingKeys: String, CodingKey { case name, value, link }

    /// Same name, value and link (`id` is UI identity, new on every decode).
    public func sameContent(as other: EnvVar) -> Bool {
        name == other.name && value == other.value && link == other.link
    }

    /// The variables to inject: valid, non-reserved names, the last
    /// occurrence of a name winning. A linked variable whose value was
    /// never copied (vault not unlocked since, entry no longer shared) is
    /// left out rather than injected empty.
    public static func environment(_ vars: [EnvVar]) -> [String: String] {
        var env: [String: String] = [:]
        for v in vars {
            let name = v.name.trimmingCharacters(in: .whitespaces)
            guard EnvSet.isValidName(name), !EnvSet.reservedNames.contains(name) else { continue }
            if v.link != nil && v.value.isEmpty { continue }
            env[name] = v.value
        }
        return env
    }

    /// Parse `.env` text: `KEY=value` lines, optional `export `, `#`
    /// comments, single or double quotes around the value (double quotes
    /// unescape `\n`, `\"`, `\\`). Lines that aren't an assignment are skipped.
    public static func parseDotEnv(_ text: String) -> [EnvVar] {
        var out: [EnvVar] = []
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let name = line[..<eq].trimmingCharacters(in: .whitespaces)
            guard EnvSet.isValidName(name) else { continue }
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = unescapeDoubleQuoted(String(value.dropFirst().dropLast()))
            } else if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
                value = String(value.dropFirst().dropLast())
            } else if let hash = value.range(of: " #") {
                value = value[..<hash.lowerBound].trimmingCharacters(in: .whitespaces)
            }
            out.append(EnvVar(name: name, value: value))
        }
        return out
    }

    private static func unescapeDoubleQuoted(_ s: String) -> String {
        var out = ""
        var escaping = false
        for c in s {
            if escaping {
                switch c {
                case "n": out.append("\n")
                case "t": out.append("\t")
                default: out.append(c)
                }
                escaping = false
            } else if c == "\\" {
                escaping = true
            } else {
                out.append(c)
            }
        }
        if escaping { out.append("\\") }
        return out
    }
}

/// Where a linked variable's value comes from: one field of a Passwords
/// entry. `entryTitle` is the title when it was linked, shown while the
/// vault is locked (titles are encrypted in the vault). Kept with the
/// variables in the Keychain, never in `state.json`.
public struct EnvVarLink: Codable, Equatable, Hashable, Sendable {
    public var entryID: String
    public var field: VaultField
    public var entryTitle: String

    public init(entryID: String, field: VaultField, entryTitle: String) {
        self.entryID = entryID
        self.field = field
        self.entryTitle = entryTitle
    }
}

/// A field of a Passwords entry a variable can take its value from.
/// Encoded as one string: `password`, `username`, `url`, `custom:<key>`.
public enum VaultField: Equatable, Hashable, Sendable, Codable {
    case password
    case username
    case url
    case custom(String)

    public var label: String {
        switch self {
        case .password: return "Password"
        case .username: return "Username"
        case .url: return "URL"
        case .custom(let key): return key
        }
    }

    public var encoded: String {
        switch self {
        case .password: return "password"
        case .username: return "username"
        case .url: return "url"
        case .custom(let key): return "custom:" + key
        }
    }

    public init?(encoded: String) {
        switch encoded {
        case "password": self = .password
        case "username": self = .username
        case "url": self = .url
        default:
            guard encoded.hasPrefix("custom:") else { return nil }
            self = .custom(String(encoded.dropFirst(7)))
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let field = VaultField(encoded: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown vault field \(raw)"))
        }
        self = field
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(encoded)
    }

    /// This field's value in `entry`; nil for a custom field it no longer has.
    public func value(in entry: VaultEntryValues) -> String? {
        switch self {
        case .password: return entry.password
        case .username: return entry.username
        case .url: return entry.url
        case .custom(let key): return entry.custom[key]
        }
    }
}

/// The fields of one unlocked Passwords entry, handed to
/// `TerminalStore.refreshVaultLinkedVars` by the app (Core doesn't see the
/// vault's types).
public struct VaultEntryValues: Equatable, Sendable {
    public var title: String
    public var username: String
    public var password: String
    public var url: String
    public var custom: [String: String]

    public init(title: String, username: String, password: String, url: String, custom: [String: String] = [:]) {
        self.title = title
        self.username = username
        self.password = password
        self.url = url
        self.custom = custom
    }
}

/// Which env set a terminal runs with. A session stamps its choice the
/// first time it spawns (the project's active set then) and keeps it, so
/// switching the project's active set never touches started terminals.
/// Persisted as `PersistedSessionV5.envSet`: `"none"` or a set id.
public enum EnvSetChoice: Equatable, Hashable, Sendable {
    case none
    case set(UUID)

    public init(_ id: UUID?) {
        self = id.map(EnvSetChoice.set) ?? .none
    }

    public init?(persisted: String?) {
        guard let persisted else { return nil }
        if persisted == "none" { self = .none; return }
        guard let id = UUID(uuidString: persisted) else { return nil }
        self = .set(id)
    }

    public var persisted: String {
        switch self {
        case .none: return "none"
        case .set(let id): return id.uuidString
        }
    }

    public var setID: UUID? {
        if case .set(let id) = self { return id }
        return nil
    }
}
