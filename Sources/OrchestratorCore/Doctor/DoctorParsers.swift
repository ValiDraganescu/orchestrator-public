import Foundation

/// Pure parsers for the tool output the doctor reads. No I/O, so each one
/// is tested against fixture strings (`DoctorTests`).
public enum DoctorParsers {

    // MARK: Versions

    /// First `N.N[.N]` in a tool's banner: `git version 2.50.1` → `2.50.1`,
    /// `gh version 2.88.1 (2026-03-12)` → `2.88.1`, `jq-1.7.1` → `1.7.1`,
    /// `v24.13.1` → `24.13.1`, `2.1.14 (Claude Code)` → `2.1.14`.
    public static func version(in text: String) -> String? {
        let pattern = #"(?<![\w.])v?(\d+\.\d+(?:\.\d+)*)"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    // MARK: gh auth status

    public struct GhAuth: Equatable, Sendable {
        public var loggedIn: Bool
        public var host: String?
        public var account: String?
        public var scopes: [String]
        public var gitProtocol: String?
        /// `keyring`, `GH_TOKEN`, a file path… whatever `gh` says in parentheses.
        public var tokenSource: String?

        public init(loggedIn: Bool, host: String? = nil, account: String? = nil, scopes: [String] = [], gitProtocol: String? = nil, tokenSource: String? = nil) {
            self.loggedIn = loggedIn
            self.host = host
            self.account = account
            self.scopes = scopes
            self.gitProtocol = gitProtocol
            self.tokenSource = tokenSource
        }
    }

    /// Parses `gh auth status` (gh ≥ 2.40 prints it on stdout, older on
    /// stderr; the doctor hands both in). Reads the first host block that
    /// is logged in; a `✗` block or "not logged into any GitHub hosts"
    /// yields `loggedIn: false`.
    public static func ghAuthStatus(_ text: String) -> GhAuth {
        var result = GhAuth(loggedIn: false)
        var currentHost: String?
        var inLoggedInBlock = false
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            // Host header: a bare hostname line (`github.com`).
            if !line.hasPrefix("✓") && !line.hasPrefix("✗") && !line.hasPrefix("-") && !line.hasPrefix("X ")
                && !line.contains(" ") && line.contains(".") {
                currentHost = line
                inLoggedInBlock = false
                continue
            }
            if line.hasPrefix("✓") || line.hasPrefix("√") {
                if result.loggedIn { continue } // keep the first logged-in account
                if let range = line.range(of: "Logged in to ") {
                    let rest = line[range.upperBound...]
                    // `github.com account ValiDraganescu (keyring)`
                    let words = rest.split(separator: " ").map(String.init)
                    if let accountIdx = words.firstIndex(of: "account"), accountIdx + 1 < words.count {
                        result.host = words.first ?? currentHost
                        result.account = words[accountIdx + 1]
                        if let src = words.last, src.hasPrefix("("), src.hasSuffix(")"), src.count > 2 {
                            result.tokenSource = String(src.dropFirst().dropLast())
                        }
                        result.loggedIn = true
                        inLoggedInBlock = true
                    }
                }
                continue
            }
            if line.hasPrefix("✗") || line.hasPrefix("X ") {
                inLoggedInBlock = false
                continue
            }
            guard inLoggedInBlock, line.hasPrefix("-") else { continue }
            let body = line.dropFirst().trimmingCharacters(in: .whitespaces)
            if let r = body.range(of: "Token scopes:") {
                let list = body[r.upperBound...]
                result.scopes = list.split(separator: ",").map {
                    $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                }.filter { !$0.isEmpty }
            } else if let r = body.range(of: "Git operations protocol:") {
                result.gitProtocol = body[r.upperBound...].trimmingCharacters(in: .whitespaces)
            }
        }
        if result.host == nil { result.host = currentHost }
        return result
    }

    // MARK: pgrep

    /// Parses `pgrep -x <name>` (one pid per line) or `pgrep -l` (`pid name`).
    public static func pids(_ text: String) -> [Int] {
        text.split(separator: "\n").compactMap { line in
            line.split(separator: " ").first.flatMap { Int($0) }
        }
    }

    // MARK: caddy / nginx

    /// `caddy version` → `v2.10.0 h1:…` → `2.10.0`; `nginx -v` → `nginx version: nginx/1.27.0` → `1.27.0`.
    public static func proxyVersion(_ text: String) -> String? {
        version(in: text)
    }

    // MARK: nvm

    /// `~/.nvm/alias/default` holds a version or an alias (`24.13.1`,
    /// `lts/*`, `node`); only a numeric one maps to a directory.
    public static func nvmDefaultVersion(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let v = version(in: t), t == v || t == "v\(v)" else { return nil }
        return v
    }
}
