import Foundation

/// Read-only view + spawn helper for the vendored `setup-local-https.sh`
/// script (see `Resources/localhost-subdomains/`). The script itself does
/// the writing — `create_localhost_subdomain` runs it inside a freshly
/// spawned Orchestrator terminal so the user can answer the inevitable
/// `sudo` prompts (port 443, LaunchDaemon plist install, nginx reload).
///
/// `list_localhost_subdomains` parses `~/.local/dev-certs/domains.txt` and
/// the active proxy config (Caddyfile or nginx.conf) so we don't have to
/// shell out for read-only queries.
public enum LocalhostSubdomains {
    /// `~/.local/dev-certs` — same constant the bash core.sh uses.
    public static var certDir: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return (home as NSString).appendingPathComponent(".local/dev-certs")
    }

    public static var domainsFile: String { (certDir as NSString).appendingPathComponent("domains.txt") }
    public static var caddyfile: String { (certDir as NSString).appendingPathComponent("Caddyfile") }
    public static var nginxConf: String { (certDir as NSString).appendingPathComponent("nginx.conf") }

    /// Locate the bundled `setup-local-https.sh`. Tries (in order):
    ///   1. `Bundle.main` — the production path inside the .app
    ///      (`make app` / `make app-v2` copies the tree to `Contents/Resources/`).
    ///   2. `Bundle.module` — SwiftPM-managed resources for `swift run` builds
    ///      (declared on `OrchestratorCore`).
    ///   3. Repo-relative filesystem walk — defensive fallback for unusual
    ///      dev configurations.
    public static func scriptPath() -> String? {
        if let url = Bundle.main.url(
            forResource: "setup-local-https",
            withExtension: "sh",
            subdirectory: "localhost-subdomains"
        ) {
            return url.path
        }
        if let url = Bundle.coreResources.url(
            forResource: "setup-local-https",
            withExtension: "sh",
            subdirectory: "localhost-subdomains"
        ) {
            return url.path
        }
        if let exec = Bundle.main.executablePath {
            var dir = URL(fileURLWithPath: exec).deletingLastPathComponent()
            for _ in 0..<6 {
                for relative in [
                    "Sources/OrchestratorCore/Resources/localhost-subdomains/setup-local-https.sh",
                    "Sources/Orchestrator/Resources/localhost-subdomains/setup-local-https.sh",
                ] {
                    let candidate = dir.appendingPathComponent(relative)
                    if FileManager.default.isExecutableFile(atPath: candidate.path) {
                        return candidate.path
                    }
                }
                dir = dir.deletingLastPathComponent()
            }
        }
        return nil
    }

    public struct Mapping {
        public let subdomain: String   // e.g. "backend.localhost"
        public let target: String      // e.g. "localhost:8080"
        public var url: String { "https://\(subdomain)" }
        /// Backend port parsed off the target ("localhost:8080" → 8080).
        /// Nil when the config carries a target shape we don't produce.
        public var port: Int? {
            guard let colon = target.lastIndex(of: ":") else { return nil }
            return Int(target[target.index(after: colon)...])
        }
    }

    /// Parse the active proxy config to extract `subdomain -> target`
    /// mappings. Detects which proxy is in use by looking at file existence
    /// (matches `core.sh`'s auto-detect rule).
    public static func listMappings() -> (proxy: String, mappings: [Mapping]) {
        let fm = FileManager.default
        if fm.fileExists(atPath: nginxConf) {
            return ("nginx", parseNginx(path: nginxConf))
        }
        if fm.fileExists(atPath: caddyfile) {
            return ("caddy", parseCaddy(path: caddyfile))
        }
        return ("none", [])
    }

    public static func listDomains() -> [String] {
        guard let data = try? String(contentsOfFile: domainsFile, encoding: .utf8) else {
            return []
        }
        return data
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Caddyfile blocks look like:
    ///   `https://backend.localhost {`
    ///   `    reverse_proxy localhost:8080`
    ///   `}`
    private static func parseCaddy(path: String) -> [Mapping] {
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        var out: [Mapping] = []
        var currentDomain: String?
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("https://"), line.hasSuffix("{") {
                let withoutBrace = line.dropLast().trimmingCharacters(in: .whitespaces)
                let host = withoutBrace.replacingOccurrences(of: "https://", with: "")
                currentDomain = host
            } else if line == "}" {
                currentDomain = nil
            } else if line.hasPrefix("reverse_proxy"), let domain = currentDomain {
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                if parts.count >= 2 {
                    out.append(Mapping(subdomain: domain, target: String(parts[1])))
                }
            }
        }
        return out
    }

    /// nginx.conf server blocks:
    ///   `server { ... server_name backend.localhost; ... proxy_pass http://localhost:8080; ... }`
    private static func parseNginx(path: String) -> [Mapping] {
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        var out: [Mapping] = []
        var currentDomain: String?
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("server_name"), line.hasSuffix(";") {
                let stripped = line
                    .replacingOccurrences(of: "server_name", with: "")
                    .replacingOccurrences(of: ";", with: "")
                    .trimmingCharacters(in: .whitespaces)
                currentDomain = stripped
            } else if line.hasPrefix("proxy_pass"), let domain = currentDomain {
                // proxy_pass http://localhost:8080;
                let stripped = line
                    .replacingOccurrences(of: "proxy_pass", with: "")
                    .replacingOccurrences(of: ";", with: "")
                    .trimmingCharacters(in: .whitespaces)
                let target = stripped.replacingOccurrences(of: "http://", with: "")
                out.append(Mapping(subdomain: domain, target: target))
                currentDomain = nil // one mapping per server block
            }
        }
        return out
    }

    /// `mysub` -> `mysub.localhost` ; rejects anything that isn't a bare
    /// `[A-Za-z0-9_-]+` label so we don't pass garbage into the bash arg
    /// validator (which would just exit 1 with no useful message back).
    public static func normalizeSubdomain(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        // Strip optional scheme + `.localhost` suffix the user may have
        // typed, then validate the remaining label.
        var label = trimmed
        if label.hasPrefix("https://") { label.removeFirst("https://".count) }
        else if label.hasPrefix("http://") { label.removeFirst("http://".count) }
        if label.hasSuffix(".localhost") {
            label.removeLast(".localhost".count)
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        if label.unicodeScalars.allSatisfy({ allowed.contains($0) }), !label.isEmpty {
            return label
        }
        return nil
    }

    /// `8080` or `localhost:8080` -> `localhost:8080`. Nil for invalid.
    public static func normalizeTarget(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let withoutHost: String
        if trimmed.hasPrefix("localhost:") {
            withoutHost = String(trimmed.dropFirst("localhost:".count))
        } else {
            withoutHost = trimmed
        }
        guard let port = Int(withoutHost), port > 0, port <= 65535 else { return nil }
        return "localhost:\(port)"
    }
}
