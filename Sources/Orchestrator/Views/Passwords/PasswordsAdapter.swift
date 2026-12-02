import SwiftUI
import OrchestratorPasswordManager

/// Adapter that projects a real `PasswordEntry` (from the vault) into
/// the DesignLab-shaped `MockPasswordEntry` the existing Passwords
/// UI expects. Strength + issue heuristics still live in the dashboard
/// rather than on the model, so the adapter defaults `strength = .medium`
/// and `issues = []`; the user-facing fields the schema NOW carries
/// (`tags`) come straight off the entry. Sharing with projects is not on
/// the entry (`VaultShares`), so rows read it separately.
enum PasswordsAdapter {
    /// Bridge a real entry into the shape DesignLab views consume.
    static func make(_ entry: PasswordEntry) -> MockPasswordEntry {
        let domain = inferDomain(from: entry.url)
        return MockPasswordEntry(
            id: entry.id,
            title: entry.title.isEmpty ? "Untitled" : entry.title,
            username: entry.username,
            url: entry.url,
            domain: domain,
            accent: accent(forDomain: domain),
            hasTOTP: entry.hasTOTP,
            strength: .medium,
            tags: entry.tags,
            updatedDaysAgo: daysSince(entry.modifiedAt),
            issues: [],
            attachmentCount: entry.attachmentCount,
            // Notes are a secret field: sealed until the detail reveals them.
            notes: nil
        )
    }

    private static func inferDomain(from urlString: String) -> String {
        guard !urlString.isEmpty else { return "" }
        if let url = URL(string: urlString), let host = url.host, !host.isEmpty {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        // Fallback: strip scheme + leading slashes manually so a bare
        // "example.com/login" still produces "example.com" without the
        // URL parser rejecting the missing scheme.
        var raw = urlString
        if let schemeEnd = raw.range(of: "://") {
            raw = String(raw[schemeEnd.upperBound...])
        }
        if let slash = raw.firstIndex(of: "/") {
            raw = String(raw[..<slash])
        }
        return raw.hasPrefix("www.") ? String(raw.dropFirst(4)) : raw
    }

    /// Stable color hash so two entries on the same domain cluster
    /// visually. The hue is derived from a simple djb2-style hash of
    /// the domain — same input always picks the same swatch.
    private static func accent(forDomain domain: String) -> Color {
        guard !domain.isEmpty else { return .secondary }
        var hash: UInt32 = 5381
        for byte in domain.utf8 {
            hash = (hash &* 33) &+ UInt32(byte)
        }
        let hue = Double(hash % 360) / 360.0
        return Color(hue: hue, saturation: 0.45, brightness: 0.65)
    }

    private static func daysSince(_ date: Date) -> Int {
        let interval = Date().timeIntervalSince(date)
        return max(0, Int(interval / 86_400))
    }
}
