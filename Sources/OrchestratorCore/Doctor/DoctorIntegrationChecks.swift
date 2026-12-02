import Foundation

/// Third-party services: is the secret in the keychain, is the service
/// reachable (3s, one request), is the token still good. Optional
/// integrations report `off` when nothing is configured.
public enum DoctorIntegrationChecks {
    public static func checks(host: DoctorHost) -> [DoctorCheck] {
        [phoneLink(host: host), browserExtension]
    }

    static func phoneLink(host: DoctorHost) -> DoctorCheck {
        DoctorCheck(id: "integrations.phone-link", group: .integrations, name: "iPhone link", neededBy: ["reminders", "passwords"]) { c in
            guard let link = await host.phoneLink() else {
                return c.ok("state is only known inside the app")
            }
            guard !link.paired.isEmpty else {
                return c.off("no iPhone paired · optional: phone alarms and vault sync need it", fix: DoctorFix.phoneTab)
            }
            let names = link.paired.map { "\"\($0)\"" }.joined(separator: ", ")
            guard link.isListening else {
                return c.attention("paired with \(names) · \(link.listener)",
                                   impact: "the iPhone can't sync alarms or the vault", fix: DoctorFix.phoneTab)
            }
            if !link.connected.isEmpty {
                return c.ok("paired with \(names) · connected now: \(link.connected.joined(separator: ", "))")
            }
            let seen = link.lastSeen.map { "last synced \(RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: Date()))" } ?? "never connected"
            return c.ok("paired with \(names) · \(link.listener) · \(seen) · it syncs whenever it's on the same Wi-Fi")
        }
    }

    static let browserExtension = DoctorCheck(id: "integrations.browser-extension", group: .integrations, name: "Browser extension", neededBy: ["passwords"]) { c in
        let status = BrowserExtensionInstaller.checkStatus()
        if !status.chromeInstalled && !status.firefoxInstalled {
            return c.attention("no native messaging host manifest for Chrome or Firefox",
                               impact: "password autofill and X drafts from the browser do not work", fix: DoctorFix.extensionTab)
        }
        if let bin = status.hostBinaryPath, !FileManager.default.isExecutableFile(atPath: bin) {
            return c.attention("host manifest points at a missing orc: \(DoctorProbe.abbreviate(bin))",
                               impact: "the extension cannot connect until the manifest is reinstalled", fix: DoctorFix.extensionTab)
        }
        var parts: [String] = []
        var missing: [String] = []
        if status.chromeInstalled { parts.append("Chrome host manifest installed") } else { missing.append("Chrome") }
        if status.firefoxInstalled { parts.append("Firefox host manifest installed") } else { missing.append("Firefox") }
        if let bin = status.hostBinaryPath, !bin.hasPrefix("/Applications/Orchestrator.app/") {
            parts.append("host: \(DoctorProbe.abbreviate(bin))")
        }
        guard missing.isEmpty else {
            return c.attention(parts.joined(separator: " · "),
                               impact: "\(missing.joined(separator: " and ")) manifest missing", fix: DoctorFix.extensionTab)
        }
        return c.ok(parts.joined(separator: " · "))
    }
}
