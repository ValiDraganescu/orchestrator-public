import Foundation
import Security

/// Thin macOS Keychain wrapper for app-managed API keys.
///
/// Generic-password items keyed on a service constant (not the bundle id, so
/// dev builds and Developer-ID builds can address the same item without
/// stepping on each other). The empty-string value semantics is "delete the
/// item" — callers don't need a separate clear path.
///
/// Ad-hoc-signed builds (`codesign --sign -`) get a fresh signing identity on
/// every rebuild, so the first read after a rebuild prompts macOS for access
/// ("Always Allow" makes future reads silent for that build's identity). A
/// Developer-ID-signed distribution sidesteps this entirely.
public enum Secrets {
    public enum Service: String, Sendable {
        /// NVD API 2.0 key (optional): 50 requests / 30 s instead of 5.
        /// Read off-main by CVE Watch's NVD lookups; set in Settings → Security.
        case nvdAPIKey = "com.orchestrator.nvd.api-key"
        /// Stock media for the video agents (`StockMediaKeys`): the user's
        /// own free keys, set in Settings → Video, read by `tools/stock`
        /// through `video_stock_keys`.
        case pexelsAPIKey = "com.orchestrator.stock.pexels"
        case pixabayAPIKey = "com.orchestrator.stock.pixabay"
        case coverrAPIKey = "com.orchestrator.stock.coverr"
        case openverseClientID = "com.orchestrator.stock.openverse-id"
        case openverseClientSecret = "com.orchestrator.stock.openverse-secret"
    }

    /// Read-through cache. `SecItemCopyMatching` is synchronous and, for a
    /// signing identity the item's ACL does not list yet (every rebuild of
    /// an ad-hoc-signed bundle), blocks until the user answers the keychain
    /// prompt — and a caller may read a secret on the
    /// main thread at every spawn. One keychain read per service per app
    /// run (absence is cached too); `set` / `delete` keep the cache in
    /// step. `warm` does the first reads off-main at boot.
    nonisolated(unsafe) private static var cache: [Service: String?] = [:]
    private static let cacheLock = NSLock()
    /// Keychain round-trips made by `get` (test seam for the cache).
    nonisolated(unsafe) static var keychainReads = 0
    /// Added to every item's service name. Empty in the app; a test sets
    /// it so it reads, writes and deletes items of its own, never the
    /// user's (test seam: the tests used to delete the real X client id).
    nonisolated(unsafe) static var serviceSuffix = ""

    /// Fill the cache for `services` so later `get`s never touch the
    /// keychain. Call off the main thread (a keychain prompt may block).
    public static func warm(_ services: [Service]) {
        for service in services { _ = get(service) }
    }

    /// Forget every cached value (the next `get` reads the keychain).
    public static func resetCache() {
        cacheLock.lock(); defer { cacheLock.unlock() }
        cache.removeAll()
    }

    public static func get(_ service: Service) -> String? {
        cacheLock.lock()
        if let cached = cache[service] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()
        let value = readKeychain(service)
        cacheLock.lock()
        keychainReads += 1
        cache[service] = .some(value)
        cacheLock.unlock()
        return value
    }

    private static func readKeychain(_ service: Service) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service.rawValue + serviceSuffix,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let s = String(data: data, encoding: .utf8) else {
            return nil
        }
        return s
    }

    private static func remember(_ service: Service, _ value: String?) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        cache[service] = .some(value)
    }

    /// Empty/whitespace value deletes the item.
    @discardableResult
    public static func set(_ service: Service, value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return delete(service)
        }
        guard let data = trimmed.data(using: .utf8) else { return false }
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service.rawValue + serviceSuffix,
        ]
        let attrs: [String: Any] = [kSecValueData as String: data]
        // SecItemUpdate first — silent if the item exists, errSecItemNotFound
        // if it doesn't. Falling back to SecItemAdd avoids the
        // "if get != nil" race that is unavoidable with check-then-write.
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attrs as CFDictionary)
        if updateStatus == errSecSuccess { remember(service, trimmed); return true }
        if updateStatus != errSecItemNotFound { return false }
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        let added = SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        if added { remember(service, trimmed) }
        return added
    }

    @discardableResult
    public static func delete(_ service: Service) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service.rawValue + serviceSuffix,
        ]
        let status = SecItemDelete(query as CFDictionary)
        let gone = status == errSecSuccess || status == errSecItemNotFound
        if gone { remember(service, nil) }
        return gone
    }
}
