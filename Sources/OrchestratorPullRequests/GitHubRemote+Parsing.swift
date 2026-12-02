import Foundation

// `origin` URL → `GitHubRemote`. Both forms git writes:
//   git@github.com:owner/repo.git
//   ssh://git@github.com/owner/repo.git
//   https://github.com/owner/repo(.git)
// A GitHub Enterprise host parses too (the host is kept); anything that is
// not `host/owner/repo` shaped is nil.

public extension GitHubRemote {
    static func parse(originURL raw: String) -> GitHubRemote? {
        let url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return nil }

        var host = ""
        var path = ""
        if let range = url.range(of: "://") {
            // scheme://[user@]host[:port]/owner/repo
            let rest = url[range.upperBound...]
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            var authority = String(rest[..<slash])
            if let at = authority.lastIndex(of: "@") { authority = String(authority[authority.index(after: at)...]) }
            if let colon = authority.firstIndex(of: ":") { authority = String(authority[..<colon]) }
            host = authority
            path = String(rest[rest.index(after: slash)...])
        } else if let colon = url.firstIndex(of: ":"), !url.contains("/") || url.firstIndex(of: "/")! > colon {
            // scp-like: [user@]host:owner/repo
            var authority = String(url[..<colon])
            if let at = authority.lastIndex(of: "@") { authority = String(authority[authority.index(after: at)...]) }
            host = authority
            path = String(url[url.index(after: colon)...])
        } else {
            return nil
        }

        guard !host.isEmpty, host.contains(".") || host == "localhost" else { return nil }
        var parts = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard parts.count >= 2 else { return nil }
        let owner = parts.removeFirst()
        var repo = parts.removeFirst()
        if repo.hasSuffix(".git") { repo.removeLast(4) }
        guard !owner.isEmpty, !repo.isEmpty else { return nil }
        return GitHubRemote(host: host.lowercased(), owner: owner, repo: repo)
    }

    /// `https://github.com/owner/repo`.
    var webURL: String { "https://\(host)/\(owner)/\(repo)" }
}
