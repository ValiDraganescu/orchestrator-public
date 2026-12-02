import Foundation
import OrchestratorShared
import Security

/// One phone (or any device) paired with this Mac.
public struct PairedDevice: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Base64 of the 32-byte pairing secret.
    public var secret: String
    public var pairedAt: Date
    /// Set by the device's first hello. A pairing nobody completed expires
    /// (`PhoneLinkDevices.pruned`).
    public var confirmedAt: Date?
    public var lastSeenAt: Date?

    public var secretData: Data? { Data(base64Encoded: secret) }
    public var isConfirmed: Bool { confirmedAt != nil }
}

/// The Mac's paired devices, secrets included, as one JSON item in the
/// Keychain (per App Support namespace, so the Test app never sees the
/// daily driver's). The Mac's link id is a UUID in UserDefaults.
public enum PhoneLinkDevices {
    /// A QR nobody scanned stops working after this long.
    public static let pairingLifetime: TimeInterval = 15 * 60

    static var keychainService: String { "com.orchestrator.phonelink.\(AppSupportNamespace.name)" }
    static let keychainAccount = "devices"
    static let macIDKey = "OrchestratorPhoneLinkMacID"

    public static var macID: String {
        if let id = UserDefaults.standard.string(forKey: macIDKey) { return id }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: macIDKey)
        return id
    }

    public static func load() -> [PairedDevice] {
        var query = baseQuery
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return [] }
        return (try? JSONDecoder().decode([PairedDevice].self, from: data)) ?? []
    }

    @discardableResult
    public static func save(_ devices: [PairedDevice]) -> Bool {
        guard let data = try? JSONEncoder().encode(devices) else { return false }
        let update = SecItemUpdate(baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var add = baseQuery
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// Drops pairings nobody completed within `pairingLifetime`.
    public static func pruned(_ devices: [PairedDevice], now: Date = Date()) -> [PairedDevice] {
        devices.filter { $0.isConfirmed || now.timeIntervalSince($0.pairedAt) < pairingLifetime }
    }

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: keychainService,
         kSecAttrAccount as String: keychainAccount]
    }
}
