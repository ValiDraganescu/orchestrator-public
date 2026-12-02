import Foundation
import OrchestratorCore

// `gh` wrapper. Every call is a subprocess of the user's own `gh` login
// (no app-owned token): list / view pull requests, post a review, post an
// issue comment. The binary is resolved the way `ClaudeBinary` resolves
// `claude` — well-known paths first (`~/bin/gh` on this machine), then the
// login shell's PATH — never hardcoded, and the process runs with that PATH
// so `gh` finds `git`, `ssh` and its credential helper.
//
// Decoding is separated from running (`GitHubCLI.Decode`) so tests parse
// captured fixtures without a subprocess, and `GitHubCLI.Runner` is
// injectable for the post path. Callers run these off the main actor.

public enum GitHubBinary {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var resolved = false
    nonisolated(unsafe) private static var cached: String?

    public static func resolve() -> String? {
        lock.lock(); defer { lock.unlock() }
        if resolved { return cached }
        resolved = true
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/bin/gh",
            "\(home)/.local/bin/gh",
            "/opt/homebrew/bin/gh",
            "/usr/local/bin/gh",
            "/run/current-system/sw/bin/gh",
        ]
        let fm = FileManager.default
        if let hit = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) {
            cached = hit
            return hit
        }
        for dir in (Shell.loginShellPATH() ?? "").split(separator: ":") {
            let path = "\(dir)/gh"
            if fm.isExecutableFile(atPath: path) { cached = path; return path }
        }
        return nil
    }

    /// Test seam: forget the cached path.
    static func resetForTesting() {
        lock.lock(); defer { lock.unlock() }
        resolved = false
        cached = nil
    }
}

public struct GitHubAuthStatus: Hashable, Sendable {
    public var host: String
    public var login: String
    public var scopes: [String]
}

public struct PostedReview: Hashable, Sendable {
    public var id: Int
    public var htmlURL: String
}

public struct ReviewComment: Hashable, Codable, Sendable {
    public var path: String
    public var line: Int
    public var side: String = "RIGHT"
    public var body: String
    public init(path: String, line: Int, body: String) {
        self.path = path
        self.line = line
        self.body = body
    }
}

public final class GitHubCLI: @unchecked Sendable {
    /// Runs `gh <args>` and returns (exit, stdout, stderr). Injected in tests.
    public typealias Runner = (_ args: [String], _ stdin: Data?, _ cwd: String?) throws -> (Int32, Data, String)

    public let runner: Runner

    public init(runner: Runner? = nil) {
        self.runner = runner ?? GitHubCLI.processRunner
    }

    public static let listFields = "number,title,author,headRefName,baseRefName,baseRefOid,headRefOid,isDraft,state,additions,deletions,changedFiles,createdAt,updatedAt,mergedAt,url,statusCheckRollup,reviewRequests"
    public static let viewFields = listFields + ",body,commits,files"

    // MARK: Commands

    public func authStatus() throws -> GitHubAuthStatus {
        // `gh auth status` prints to stderr on older versions and to stdout
        // on newer ones; read both. Exit 1 = not logged in.
        let (exit, out, err) = try runner(["auth", "status"], nil, nil)
        let text = String(decoding: out, as: UTF8.self) + "\n" + err
        guard exit == 0, let status = GitHubCLI.Decode.authStatus(text) else {
            throw PullRequestError.ghNotAvailable(exit == 0 ? "could not read `gh auth status`" : GitHubCLI.oneLine(text.isEmpty ? "not logged in" : text))
        }
        return status
    }

    /// The login of the active `gh` account on `host` (`gh api user`).
    public func login(host: String) throws -> String {
        let data = try run(["api", "--hostname", host, "user", "--jq", ".login"], remote: nil)
        let login = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !login.isEmpty else { throw PullRequestError.ghFailed(command: "gh api user", output: "empty login") }
        return login
    }

    /// `login` (the user's, see `login(host:)`) marks `reviewRequested`.
    public func listPullRequests(remote: GitHubRemote, state: PullRequestState, limit: Int, login: String? = nil) throws -> [PullRequestSummary] {
        let data = try run(["pr", "list", "--repo", remote.slug, "--state", state.rawValue, "--limit", String(max(1, limit)), "--json", GitHubCLI.listFields], remote: remote)
        return try GitHubCLI.Decode.summaries(data, login: login)
    }

    public func pullRequest(remote: GitHubRemote, number: Int, login: String? = nil) throws -> PullRequestDetail {
        let data = try run(["pr", "view", String(number), "--repo", remote.slug, "--json", GitHubCLI.viewFields], remote: remote)
        return try GitHubCLI.Decode.detail(data, login: login)
    }

    /// Where the PR's branch lives right now, for pushing the reviewer's
    /// tests with the review (`ReviewTestPush`).
    public func pushTarget(remote: GitHubRemote, number: Int) throws -> PushTarget {
        let data = try run(["pr", "view", String(number), "--repo", remote.slug, "--json", "headRefName,headRefOid,isCrossRepository,headRepository,headRepositoryOwner,maintainerCanModify"], remote: remote)
        return try GitHubCLI.Decode.pushTarget(data, fallback: remote)
    }

    /// `POST /repos/{o}/{r}/pulls/{n}/reviews` with the body on stdin.
    public func postReview(remote: GitHubRemote, number: Int, commitID: String, event: String, body: String, comments: [ReviewComment]) throws -> PostedReview {
        let payload = GitHubCLI.reviewPayload(commitID: commitID, event: event, body: body, comments: comments)
        let data = try run(["api", "-X", "POST", "--hostname", remote.host, "repos/\(remote.slug)/pulls/\(number)/reviews", "--input", "-"], remote: remote, stdin: payload)
        return try GitHubCLI.Decode.postedReview(data)
    }

    /// `POST /repos/{o}/{r}/issues/{n}/comments` (a PR is an issue).
    public func postIssueComment(remote: GitHubRemote, number: Int, body: String) throws -> String {
        let payload = try JSONSerialization.data(withJSONObject: ["body": body])
        let data = try run(["api", "-X", "POST", "--hostname", remote.host, "repos/\(remote.slug)/issues/\(number)/comments", "--input", "-"], remote: remote, stdin: payload)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], let url = obj["html_url"] as? String else {
            throw PullRequestError.ghFailed(command: "api issues/\(number)/comments", output: "no html_url in response")
        }
        return url
    }

    public static func reviewPayload(commitID: String, event: String, body: String, comments: [ReviewComment]) -> Data {
        var obj: [String: Any] = ["commit_id": commitID, "event": event, "body": body]
        obj["comments"] = comments.map { ["path": $0.path, "line": $0.line, "side": $0.side, "body": $0.body] as [String: Any] }
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
    }

    // MARK: Running

    private func run(_ args: [String], remote: GitHubRemote?, stdin: Data? = nil) throws -> Data {
        let (exit, out, err) = try runner(args, stdin, nil)
        guard exit == 0 else {
            var text = err.isEmpty ? String(decoding: out, as: UTF8.self) : err
            // `gh api` prints a bare "HTTP 422" to stderr; GitHub's reason
            // is in the JSON reply on stdout.
            if let reason = GitHubCLI.apiErrorReason(out), !text.contains(reason) { text += " · " + reason }
            throw PullRequestError.ghFailed(command: "gh " + args.prefix(3).joined(separator: " "), output: GitHubCLI.oneLine(text))
        }
        return out
    }

    /// GitHub's reason from an error reply: `message`, then each of
    /// `errors[]` (a string, or its `message` / `field` + `code`).
    static func apiErrorReason(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var parts: [String] = []
        if let message = obj["message"] as? String, !message.isEmpty { parts.append(message) }
        for item in obj["errors"] as? [Any] ?? [] {
            if let s = item as? String { parts.append(s) }
            else if let d = item as? [String: Any] {
                if let m = d["message"] as? String { parts.append(m) }
                else { parts.append([d["resource"], d["field"], d["code"]].compactMap { $0 as? String }.joined(separator: " ")) }
            }
        }
        let reason = parts.filter { !$0.isEmpty }.joined(separator: ": ")
        return reason.isEmpty ? nil : reason
    }

    /// Whether a failed review post was refused for an inline comment's
    /// anchor (a line or path outside the diff), the one 422 that folding
    /// the comments into the body fixes.
    public static func isAnchorRejection(_ output: String) -> Bool {
        let text = output.lowercased()
        return ["could not be resolved", "part of the diff", "pull_request_review_thread", "position", "diff hunk"].contains { text.contains($0) }
    }

    static func oneLine(_ s: String) -> String {
        s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The real thing: spawn `gh` with the login shell's PATH, drain both
    /// pipes before waiting (a 64 KB pipe deadlocks `waitUntilExit`).
    public static let processRunner: Runner = { args, stdin, cwd in
        guard let gh = GitHubBinary.resolve() else {
            throw PullRequestError.ghNotAvailable("gh not found in ~/bin, /opt/homebrew/bin, /usr/local/bin or the login shell PATH — install GitHub CLI (https://cli.github.com) and run `gh auth login`")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: gh)
        proc.arguments = args
        if let cwd { proc.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        var env = ProcessInfo.processInfo.environment
        if let path = Shell.loginShellPATH(), !path.isEmpty { env["PATH"] = path }
        env["GH_PROMPT_DISABLED"] = "1"
        env["GH_NO_UPDATE_NOTIFIER"] = "1"
        env["NO_COLOR"] = "1"
        env["GIT_TERMINAL_PROMPT"] = "0"
        proc.environment = env
        let outPipe = Pipe(), errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        let inPipe: Pipe? = stdin == nil ? nil : Pipe()
        if let inPipe { proc.standardInput = inPipe } else { proc.standardInput = FileHandle.nullDevice }
        try proc.run()
        if let inPipe, let stdin {
            try? inPipe.fileHandleForWriting.write(contentsOf: stdin)
            try? inPipe.fileHandleForWriting.close()
        }
        let errBox = Drain(errPipe.fileHandleForReading)
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        let err = errBox.wait()
        proc.waitUntilExit()
        return (proc.terminationStatus, out, String(decoding: err, as: UTF8.self))
    }

    private final class Drain: @unchecked Sendable {
        private var data = Data()
        private let done = DispatchSemaphore(value: 0)
        init(_ handle: FileHandle) {
            DispatchQueue.global(qos: .userInitiated).async {
                self.data = handle.readDataToEndOfFile()
                self.done.signal()
            }
        }
        func wait() -> Data { done.wait(); return data }
    }

    // MARK: Decoding (pure; fixtures in the tests)

    public enum Decode {
        struct Author: Decodable { var login: String?; var name: String?; var isBot: Bool? }
        struct CheckRun: Decodable {
            var typename: String?
            var name: String?
            var context: String?
            var status: String?
            var conclusion: String?
            var state: String?
            var startedAt: String?
            var completedAt: String?
            var detailsUrl: String?
            var targetUrl: String?
            var workflowName: String?
            enum CodingKeys: String, CodingKey {
                case typename = "__typename", name, context, status, conclusion, state, startedAt, completedAt, detailsUrl, targetUrl, workflowName
            }
        }
        struct Summary: Decodable {
            var number: Int
            var title: String
            var author: Author?
            var headRefName: String
            var baseRefName: String
            var baseRefOid: String?
            var headRefOid: String
            var isDraft: Bool?
            var state: String
            var additions: Int?
            var deletions: Int?
            var changedFiles: Int?
            var createdAt: Date
            var updatedAt: Date
            var mergedAt: Date?
            var url: String
            var statusCheckRollup: [CheckRun]?
            var reviewRequests: [ReviewRequest]?
        }
        /// `reviewRequests[]`: a User (`login`) or a Team (`slug`, `name`).
        struct ReviewRequest: Decodable {
            var typename: String?
            var login: String?
            var slug: String?
            var name: String?
            enum CodingKeys: String, CodingKey { case typename = "__typename", login, slug, name }
        }
        struct Commit: Decodable { var oid: String? }
        struct File: Decodable { var path: String; var additions: Int?; var deletions: Int?; var changeType: String? }
        struct Detail: Decodable {
            var number: Int
            var title: String
            var author: Author?
            var headRefName: String
            var baseRefName: String
            var baseRefOid: String?
            var headRefOid: String
            var isDraft: Bool?
            var state: String
            var additions: Int?
            var deletions: Int?
            var changedFiles: Int?
            var createdAt: Date
            var updatedAt: Date
            var mergedAt: Date?
            var url: String
            var statusCheckRollup: [CheckRun]?
            var reviewRequests: [ReviewRequest]?
            var body: String?
            var commits: [Commit]?
            var files: [File]?
        }

        static var decoder: JSONDecoder {
            let d = JSONDecoder()
            d.dateDecodingStrategy = .iso8601
            return d
        }

        /// `login` = the user's, so `reviewRequested` can be computed.
        public static func summaries(_ data: Data, login: String? = nil) throws -> [PullRequestSummary] {
            try decoder.decode([Summary].self, from: data).map { summary($0, login: login) }
        }

        public static func detail(_ data: Data, login: String? = nil) throws -> PullRequestDetail {
            let d = try decoder.decode(Detail.self, from: data)
            let s = Summary(number: d.number, title: d.title, author: d.author, headRefName: d.headRefName, baseRefName: d.baseRefName, baseRefOid: d.baseRefOid, headRefOid: d.headRefOid, isDraft: d.isDraft, state: d.state, additions: d.additions, deletions: d.deletions, changedFiles: d.changedFiles, createdAt: d.createdAt, updatedAt: d.updatedAt, mergedAt: d.mergedAt, url: d.url, statusCheckRollup: d.statusCheckRollup, reviewRequests: d.reviewRequests)
            return PullRequestDetail(
                summary: summary(s, login: login),
                body: d.body ?? "",
                commitCount: d.commits?.count ?? 0,
                checks: (d.statusCheckRollup ?? []).map(check),
                files: (d.files ?? []).map { PullRequestFile(path: $0.path, additions: $0.additions ?? 0, deletions: $0.deletions ?? 0, status: fileStatus($0.changeType)) }
            )
        }

        public static func pushTarget(_ data: Data, fallback: GitHubRemote) throws -> PushTarget {
            struct Owner: Decodable { var login: String? }
            struct Repo: Decodable { var name: String? }
            struct Raw: Decodable {
                var headRefName: String
                var headRefOid: String
                var isCrossRepository: Bool?
                var headRepository: Repo?
                var headRepositoryOwner: Owner?
                var maintainerCanModify: Bool?
            }
            let r = try decoder.decode(Raw.self, from: data)
            return PushTarget(
                branch: r.headRefName, headSHA: r.headRefOid, isCrossRepository: r.isCrossRepository ?? false,
                owner: r.headRepositoryOwner?.login ?? fallback.owner, repo: r.headRepository?.name ?? fallback.repo,
                maintainerCanModify: r.maintainerCanModify ?? false)
        }

        public static func postedReview(_ data: Data) throws -> PostedReview {
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = (obj["id"] as? NSNumber)?.intValue else {
                throw PullRequestError.ghFailed(command: "api pulls/reviews", output: "no review id in response")
            }
            return PostedReview(id: id, htmlURL: obj["html_url"] as? String ?? "")
        }

        /// `gh auth status` text → login + scopes of the active account.
        public static func authStatus(_ text: String) -> GitHubAuthStatus? {
            var host = "github.com"
            var login: String?
            var scopes: [String] = []
            for raw in text.split(separator: "\n") {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty { continue }
                if !line.hasPrefix("-") && !line.hasPrefix("✓") && !line.hasPrefix("X") && !line.contains(" ") { host = line; continue }
                if login == nil, let r = line.range(of: "Logged in to ") {
                    let rest = line[r.upperBound...]
                    let parts = rest.split(separator: " ").map(String.init)
                    // "github.com account ValiDraganescu (keyring)"
                    if parts.count >= 3, parts[1] == "account" { host = parts[0]; login = parts[2] }
                    else if parts.count >= 2, parts[1] == "as" { host = parts[0]; login = parts.count > 2 ? parts[2] : nil }
                }
                if let r = line.range(of: "Token scopes:") {
                    scopes = line[r.upperBound...].split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " '\"")) }.filter { !$0.isEmpty }
                }
            }
            guard let login else { return nil }
            return GitHubAuthStatus(host: host, login: login, scopes: scopes)
        }

        static func summary(_ s: Summary, login: String? = nil) -> PullRequestSummary {
            let requested = (s.reviewRequests ?? []).compactMap { $0.login }.filter { !$0.isEmpty }
            let mine = login.map { me in requested.contains { $0.caseInsensitiveCompare(me) == .orderedSame } } ?? false
            return PullRequestSummary(
                number: s.number,
                title: s.title,
                author: s.author?.login.flatMap { $0.isEmpty ? nil : $0 } ?? s.author?.name ?? "",
                headRef: s.headRefName,
                baseRef: s.baseRefName,
                headSHA: s.headRefOid,
                isDraft: s.isDraft ?? false,
                state: state(s.state, mergedAt: s.mergedAt),
                additions: s.additions ?? 0,
                deletions: s.deletions ?? 0,
                changedFiles: s.changedFiles ?? 0,
                createdAt: s.createdAt,
                updatedAt: s.updatedAt,
                mergedAt: s.mergedAt,
                url: s.url,
                checks: rollup((s.statusCheckRollup ?? []).map(check)),
                requestedReviewers: requested,
                reviewRequested: mine,
                baseSHA: s.baseRefOid.flatMap { $0.isEmpty ? nil : $0 }
            )
        }

        static func state(_ raw: String, mergedAt: Date?) -> PullRequestState {
            switch raw.uppercased() {
            case "MERGED": return .merged
            case "CLOSED": return mergedAt == nil ? .closed : .merged
            default: return .open
            }
        }

        static func fileStatus(_ changeType: String?) -> String {
            switch (changeType ?? "").uppercased() {
            case "ADDED": return "added"
            case "DELETED", "REMOVED": return "removed"
            case "RENAMED": return "renamed"
            case "COPIED": return "copied"
            default: return "modified"
            }
        }

        /// One `statusCheckRollup` entry → a check. GitHub mixes two
        /// shapes: `CheckRun` (status + conclusion) and `StatusContext`
        /// (`context` + `state`).
        static func check(_ c: CheckRun) -> PullRequestCheck {
            let name = c.name ?? c.context ?? "check"
            let status: CheckStatus
            if c.typename == "StatusContext" || (c.conclusion == nil && c.state != nil) {
                switch (c.state ?? "").uppercased() {
                case "SUCCESS": status = .success
                case "FAILURE", "ERROR": status = .failure
                case "PENDING", "EXPECTED": status = .pending
                default: status = .pending
                }
            } else {
                switch (c.status ?? "").uppercased() {
                case "COMPLETED":
                    switch (c.conclusion ?? "").uppercased() {
                    case "SUCCESS", "NEUTRAL": status = .success
                    case "SKIPPED": status = .skipped
                    case "CANCELLED": status = .cancelled
                    case "FAILURE", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE", "STALE": status = .failure
                    default: status = .failure
                    }
                default: status = .pending
                }
            }
            var duration: Int?
            let iso = ISO8601DateFormatter()
            if let s = c.startedAt.flatMap(iso.date(from:)), let e = c.completedAt.flatMap(iso.date(from:)) {
                duration = max(0, Int(e.timeIntervalSince(s)))
            }
            return PullRequestCheck(name: name, status: status, durationSeconds: duration, url: c.detailsUrl ?? c.targetUrl)
        }

        /// Roll-up as the list shows it: any failure → failing; any pending
        /// → pending; else passing (skipped/cancelled count as done, not as
        /// failures); no checks → none.
        public static func rollup(_ checks: [PullRequestCheck]) -> CheckRollup {
            guard !checks.isEmpty else { return .none }
            let failed = checks.filter { $0.status == .failure }.count
            if failed > 0 { return .failing(failed: failed, total: checks.count) }
            let pending = checks.filter { $0.status == .pending }.count
            if pending > 0 { return .pending(done: checks.count - pending, total: checks.count) }
            return .passing(total: checks.count)
        }
    }
}
