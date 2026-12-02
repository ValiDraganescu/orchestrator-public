import Foundation
import Security

/// Where an env set's variables are kept. The Keychain in the app; an
/// in-memory store in tests.
public protocol EnvSetStorage: Sendable {
    func read(_ setID: UUID) -> [EnvVar]?
    func write(_ setID: UUID, label: String, vars: [EnvVar]) -> Bool
    func delete(_ setID: UUID) -> Bool
}

/// The variables of every env set, in the macOS Keychain: one
/// generic-password item per set (service `com.orchestrator.env-set`,
/// account = set id, data = the JSON-encoded `[EnvVar]`).
///
/// Read-through cache like `Secrets`: `SecItemCopyMatching` is synchronous
/// and `TerminalStore.wireAndResume` runs on main at every spawn, so each
/// set is read at most once per app run (`warm` does it off-main at boot).
public enum EnvSetVault {
    nonisolated(unsafe) public static var storage: EnvSetStorage = KeychainEnvSetStorage()
    nonisolated(unsafe) private static var cache: [UUID: [EnvVar]] = [:]
    private static let lock = NSLock()

    public static func vars(_ setID: UUID) -> [EnvVar] {
        lock.lock()
        if let hit = cache[setID] { lock.unlock(); return hit }
        lock.unlock()
        let value = storage.read(setID) ?? []
        lock.lock(); cache[setID] = value; lock.unlock()
        return value
    }

    /// The environment a set injects (invalid and reserved names dropped).
    public static func environment(_ setID: UUID) -> [String: String] {
        EnvVar.environment(vars(setID))
    }

    @discardableResult
    public static func save(_ setID: UUID, name: String, vars: [EnvVar]) -> Bool {
        let ok = storage.write(setID, label: "Orchestrator env set \u{201C}\(name)\u{201D}", vars: vars)
        if ok { lock.lock(); cache[setID] = vars; lock.unlock() }
        return ok
    }

    @discardableResult
    public static func delete(_ setID: UUID) -> Bool {
        let ok = storage.delete(setID)
        if ok { lock.lock(); cache[setID] = nil; lock.unlock() }
        return ok
    }

    /// Fill the cache. Call off the main thread.
    public static func warm(_ setIDs: [UUID]) {
        for id in setIDs { _ = vars(id) }
    }

    /// Forget cached values (tests).
    public static func resetCache() {
        lock.lock(); cache.removeAll(); lock.unlock()
    }
}

public struct KeychainEnvSetStorage: EnvSetStorage {
    static let service = "com.orchestrator.env-set"

    public init() {}

    private func baseQuery(_ setID: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: setID.uuidString,
        ]
    }

    public func read(_ setID: UUID) -> [EnvVar]? {
        var query = baseQuery(setID)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode([EnvVar].self, from: data)
    }

    public func write(_ setID: UUID, label: String, vars: [EnvVar]) -> Bool {
        guard let data = try? JSONEncoder().encode(vars) else { return false }
        let attrs: [String: Any] = [kSecValueData as String: data, kSecAttrLabel as String: label]
        let status = SecItemUpdate(baseQuery(setID) as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = baseQuery(setID)
        add.merge(attrs) { _, new in new }
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    public func delete(_ setID: UUID) -> Bool {
        let status = SecItemDelete(baseQuery(setID) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// In-memory storage for tests.
public final class InMemoryEnvSetStorage: EnvSetStorage, @unchecked Sendable {
    private var items: [UUID: [EnvVar]] = [:]
    private let lock = NSLock()
    public init() {}
    public func read(_ setID: UUID) -> [EnvVar]? { lock.lock(); defer { lock.unlock() }; return items[setID] }
    public func write(_ setID: UUID, label: String, vars: [EnvVar]) -> Bool { lock.lock(); items[setID] = vars; lock.unlock(); return true }
    public func delete(_ setID: UUID) -> Bool { lock.lock(); items[setID] = nil; lock.unlock(); return true }
}
