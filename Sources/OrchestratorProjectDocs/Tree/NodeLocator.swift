import Foundation
import OrchestratorCore

/// Finds `node` for the Project tree's runner, the way the app finds its other tools: the
/// login shell's PATH first (where nvm, Nix and friends put it), then nvm's own folder, then
/// the well-known directories and the app's PATH.
///
/// `Shell.loginShellPATH()` asks the login shell once per app run, so `locate` is for code
/// off the main actor only (never a view body, never a `static let`).
public enum NodeLocator {
    nonisolated(unsafe) private static var cached: String?
    private static let lock = NSLock()

    /// The `node` binary; nil when there is none. A found one is remembered while it stays executable.
    public static func locate() -> String? {
        lock.lock()
        let known = cached
        lock.unlock()
        if let known, FileManager.default.isExecutableFile(atPath: known) { return known }
        let found = find(loginPATH: Shell.loginShellPATH(), home: NSHomeDirectory(),
                         environment: ProcessInfo.processInfo.environment)
        lock.lock()
        cached = found
        lock.unlock()
        return found
    }

    /// The search itself, over the given places.
    static func find(loginPATH: String?, home: String, environment: [String: String],
                     wellKnown: [String]? = nil) -> String? {
        let files = FileManager.default
        func first(in directories: [String]) -> String? {
            directories.map { "\($0)/node" }.first { files.isExecutableFile(atPath: $0) }
        }
        if let path = first(in: (loginPATH ?? "").split(separator: ":").map(String.init)) { return path }
        if let path = nvmNode(home: home) { return path }
        let known = wellKnown ?? [
            "/opt/homebrew/bin", "/usr/local/bin", "/run/current-system/sw/bin", "\(home)/.nix-profile/bin",
            "/etc/profiles/per-user/\(NSUserName())/bin", "/nix/var/nix/profiles/default/bin",
            "\(home)/.volta/bin", "\(home)/.local/bin", "/opt/local/bin", "/usr/bin",
        ]
        return first(in: known + (environment["PATH"] ?? "").split(separator: ":").map(String.init))
    }

    /// nvm's default version when `~/.nvm/alias/default` names one that is installed, else the
    /// newest installed version.
    static func nvmNode(home: String) -> String? {
        let files = FileManager.default
        let versions = "\(home)/.nvm/versions/node"
        let installed = ((try? files.contentsOfDirectory(atPath: versions)) ?? [])
            .filter { $0.hasPrefix("v") && files.isExecutableFile(atPath: "\(versions)/\($0)/bin/node") }
        guard !installed.isEmpty else { return nil }
        func numbers(_ version: String) -> [Int] { version.dropFirst().split(separator: ".").map { Int($0) ?? 0 } }
        let newestFirst = installed.sorted { numbers($0).lexicographicallyPrecedes(numbers($1)) }.reversed()
        let alias = (try? String(contentsOfFile: "\(home)/.nvm/alias/default", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // `24`, `24.13`, `v24.13.1`: the newest installed version it is a prefix of. An alias
        // by name (`lts/*`, `node`) falls through to the newest installed.
        let wanted = alias.hasPrefix("v") ? String(alias.dropFirst()) : alias
        if let first = wanted.first, first.isNumber,
           let match = newestFirst.first(where: { $0.dropFirst() == wanted || $0.dropFirst().hasPrefix(wanted + ".") }) {
            return "\(versions)/\(match)/bin/node"
        }
        return newestFirst.first.map { "\(versions)/\($0)/bin/node" }
    }
}
