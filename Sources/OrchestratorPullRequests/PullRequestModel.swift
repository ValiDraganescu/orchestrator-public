import Foundation
import OrchestratorCore

// Domain types of the Pull request review context. Wire shapes for the
// control socket / MCP tools are derived from these (see
// `PullRequestControlHandlers`); the UI reads them through
// `PullRequestStore`.

/// `owner/repo` on a GitHub host, parsed from the project's `origin`.
public struct GitHubRemote: Hashable, Codable, Sendable {
    public var host: String
    public var owner: String
    public var repo: String

    public init(host: String = "github.com", owner: String, repo: String) {
        self.host = host
        self.owner = owner
        self.repo = repo
    }

    public var slug: String { "\(owner)/\(repo)" }
}

public enum PullRequestState: String, Codable, Sendable {
    case open, merged, closed
}

/// Roll-up of a PR's checks as the list shows it.
public enum CheckRollup: Codable, Hashable, Sendable {
    case none
    case passing(total: Int)
    case pending(done: Int, total: Int)
    case failing(failed: Int, total: Int)
}

public struct PullRequestSummary: Identifiable, Hashable, Codable, Sendable {
    public var id: Int { number }
    public var number: Int
    public var title: String
    public var author: String
    public var headRef: String
    public var baseRef: String
    /// The base commit GitHub diffs the PR against (`baseRefOid`); nil
    /// from an older `gh`. Pinned on the review at `startReview`.
    public var baseSHA: String?
    public var headSHA: String
    public var isDraft: Bool
    public var state: PullRequestState
    public var additions: Int
    public var deletions: Int
    public var changedFiles: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var mergedAt: Date?
    public var url: String
    public var checks: CheckRollup
    /// Logins of the users whose review was requested (teams are not
    /// expanded; GitHub does not say who is in them).
    public var requestedReviewers: [String]
    /// True when the user's `gh` login is among `requestedReviewers`;
    /// false when the login is unknown.
    public var reviewRequested: Bool

    public init(number: Int, title: String, author: String, headRef: String, baseRef: String, headSHA: String, isDraft: Bool, state: PullRequestState, additions: Int, deletions: Int, changedFiles: Int, createdAt: Date, updatedAt: Date, mergedAt: Date? = nil, url: String, checks: CheckRollup, requestedReviewers: [String] = [], reviewRequested: Bool = false, baseSHA: String? = nil) {
        self.number = number
        self.title = title
        self.author = author
        self.headRef = headRef
        self.baseRef = baseRef
        self.headSHA = headSHA
        self.isDraft = isDraft
        self.state = state
        self.additions = additions
        self.deletions = deletions
        self.changedFiles = changedFiles
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.mergedAt = mergedAt
        self.url = url
        self.checks = checks
        self.requestedReviewers = requestedReviewers
        self.reviewRequested = reviewRequested
        self.baseSHA = baseSHA
    }
}

public enum CheckStatus: String, Codable, Sendable {
    case success, failure, pending, skipped, cancelled
}

public struct PullRequestCheck: Hashable, Codable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var status: CheckStatus
    public var durationSeconds: Int?
    public var url: String?

    public init(name: String, status: CheckStatus, durationSeconds: Int? = nil, url: String? = nil) {
        self.name = name
        self.status = status
        self.durationSeconds = durationSeconds
        self.url = url
    }
}

public struct PullRequestFile: Hashable, Codable, Sendable, Identifiable {
    public var id: String { path }
    public var path: String
    public var additions: Int
    public var deletions: Int
    /// `added` / `modified` / `removed` / `renamed` as GitHub reports it.
    public var status: String

    public init(path: String, additions: Int, deletions: Int, status: String) {
        self.path = path
        self.additions = additions
        self.deletions = deletions
        self.status = status
    }
}

public struct PullRequestDetail: Hashable, Codable, Sendable {
    public var summary: PullRequestSummary
    public var body: String
    public var commitCount: Int
    public var checks: [PullRequestCheck]
    public var files: [PullRequestFile]

    public init(summary: PullRequestSummary, body: String, commitCount: Int, checks: [PullRequestCheck], files: [PullRequestFile]) {
        self.summary = summary
        self.body = body
        self.commitCount = commitCount
        self.checks = checks
        self.files = files
    }
}

public enum FindingSeverity: String, Codable, CaseIterable, Sendable {
    case blocking
    case shouldFix = "should_fix"
    case nit

    public var label: String {
        switch self {
        case .blocking: return "Blocking"
        case .shouldFix: return "Should fix"
        case .nit: return "Nit"
        }
    }
}

/// Who filed the finding: the reviewer's first pass, the reviewer during
/// the discussion, or the operator by hand.
public enum FindingOrigin: String, Codable, Sendable {
    case reviewer, discussion
    case byOperator = "operator"
}

public struct Finding: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var reviewID: String
    public var severity: FindingSeverity
    public var title: String
    /// Repo-relative path; nil for findings about the PR itself (body, title).
    public var path: String?
    /// Line in the PR head's version of `path`.
    public var line: Int?
    /// The inline comment as the reviewer wrote it.
    public var body: String
    /// The operator's rewrite; `postedBody` prefers it.
    public var editedBody: String?
    public var evidence: String?
    public var origin: FindingOrigin
    /// Ticked = goes into the review.
    public var included: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = UUID().uuidString, reviewID: String, severity: FindingSeverity, title: String, path: String? = nil, line: Int? = nil, body: String, editedBody: String? = nil, evidence: String? = nil, origin: FindingOrigin, included: Bool = true, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.reviewID = reviewID
        self.severity = severity
        self.title = title
        self.path = path
        self.line = line
        self.body = body
        self.editedBody = editedBody
        self.evidence = evidence
        self.origin = origin
        self.included = included
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var postedBody: String { editedBody ?? body }
    public var location: String? {
        guard let path else { return nil }
        if let line { return "\(path):\(line)" }
        return path
    }
}

public enum ReviewVerdict: String, Codable, CaseIterable, Sendable {
    case approve
    case comment
    case requestChanges = "request_changes"

    public var label: String {
        switch self {
        case .approve: return "Approve"
        case .comment: return "Comment only"
        case .requestChanges: return "Request changes"
        }
    }

    /// What can be posted: GitHub refuses an approval or a change request
    /// from the pull request's own author (422), so on your own PR every
    /// verdict is a comment.
    public func postable(ownPullRequest: Bool) -> ReviewVerdict {
        ownPullRequest ? .comment : self
    }

    /// Whether `login` wrote the pull request `author` opened.
    public static func isOwn(author: String, login: String?) -> Bool {
        guard let login, !login.isEmpty else { return false }
        return author.caseInsensitiveCompare(login) == .orderedSame
    }

    /// GitHub's `event` value for `POST /pulls/{n}/reviews`.
    public var gitHubEvent: String {
        switch self {
        case .approve: return "APPROVE"
        case .comment: return "COMMENT"
        case .requestChanges: return "REQUEST_CHANGES"
        }
    }
}

public enum ReviewStatus: String, Codable, Sendable {
    /// Worktree being prepared / reviewer booting.
    case starting
    /// Reviewer session alive; findings arriving or discussion ongoing.
    case active
    /// Reviewer session gone (closed / exited); draft still editable.
    case detached
    case posted
    case discarded
}

/// One review of one PR head: the worktree, the reviewer terminal, the
/// draft (verdict + summary) and, through `Finding.reviewID`, the findings.
public struct ReviewRecord: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var projectID: UUID
    public var remote: GitHubRemote
    public var number: Int
    public var headSHA: String
    public var baseRef: String
    /// The diff base pinned at checkout (`PullRequestGit.pinBase`): what
    /// `changedPaths` / `diff` and the reviewer's `git diff` compare the
    /// head against, whatever happens to `origin/<baseRef>` afterwards.
    /// nil on reviews from before schema v3 (they diff against the live
    /// merge-base).
    public var baseSHA: String?
    public var worktreePath: String?
    public var branch: String?
    /// The reviewer terminal (`TerminalSession.id`), nil once detached.
    public var sessionID: UUID?
    public var engine: AgentEngine
    public var agent: String?
    public var model: String?
    public var effort: String?
    /// What the reviewer proposed at the end of its first pass.
    public var suggestedVerdict: ReviewVerdict?
    /// What the operator chose; nil = not chosen yet (UI falls back to suggested).
    public var verdict: ReviewVerdict?
    /// Summary comment written from the included findings when the review
    /// was posted (`ReviewSummaryWriter`); empty before. Reviews from
    /// before that hold the reviewer's report text until they are posted.
    public var summary: String
    /// The operator's own summary; `postedSummary` prefers it, and posting
    /// writes none when it is set.
    public var editedSummary: String?
    public var status: ReviewStatus
    public var postedReviewID: Int?
    public var postedURL: String?
    public var postedAt: Date?
    /// When the reviewer's `VERDICT:` report was read; nil while the first
    /// pass runs (and again after "Re-run first pass").
    public var firstPassFinishedAt: Date?
    /// When the current first pass began: the brief typed by `startReview`,
    /// a start-again, "Re-run first pass", or a resume that re-armed it.
    /// The UI counts the pass from here, not from `createdAt`.
    public var firstPassStartedAt: Date
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = UUID().uuidString, projectID: UUID, remote: GitHubRemote, number: Int, headSHA: String, baseRef: String, baseSHA: String? = nil, worktreePath: String? = nil, branch: String? = nil, sessionID: UUID? = nil, engine: AgentEngine = .claude, agent: String? = nil, model: String? = nil, effort: String? = nil, suggestedVerdict: ReviewVerdict? = nil, verdict: ReviewVerdict? = nil, summary: String = "", editedSummary: String? = nil, status: ReviewStatus = .starting, postedReviewID: Int? = nil, postedURL: String? = nil, postedAt: Date? = nil, firstPassFinishedAt: Date? = nil, firstPassStartedAt: Date? = nil, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.projectID = projectID
        self.remote = remote
        self.number = number
        self.headSHA = headSHA
        self.baseRef = baseRef
        self.baseSHA = baseSHA
        self.worktreePath = worktreePath
        self.branch = branch
        self.sessionID = sessionID
        self.engine = engine
        self.agent = agent
        self.model = model
        self.effort = effort
        self.suggestedVerdict = suggestedVerdict
        self.verdict = verdict
        self.summary = summary
        self.editedSummary = editedSummary
        self.status = status
        self.postedReviewID = postedReviewID
        self.postedURL = postedURL
        self.postedAt = postedAt
        self.firstPassFinishedAt = firstPassFinishedAt
        self.firstPassStartedAt = firstPassStartedAt ?? createdAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var postedSummary: String { editedSummary ?? summary }
    public var effectiveVerdict: ReviewVerdict { verdict ?? suggestedVerdict ?? .comment }
}


public enum PullRequestError: Error, LocalizedError, Sendable {
    case notImplemented(String)
    case noGitHubRemote
    case ghNotAvailable(String)
    case ghFailed(command: String, output: String)
    case reviewNotFound
    case findingNotFound
    case noReviewerSession
    case invalidArgument(String)

    public var errorDescription: String? {
        switch self {
        case .notImplemented(let what): return "\(what) is not implemented yet"
        case .noGitHubRemote: return "No GitHub remote on this project"
        case .ghNotAvailable(let why): return "gh is not usable: \(why)"
        case .ghFailed(let command, let output): return "gh failed (\(command)): \(output)"
        case .reviewNotFound: return "No review for that pull request"
        case .findingNotFound: return "No such finding"
        case .noReviewerSession: return "The reviewer session is gone"
        case .invalidArgument(let why): return why
        }
    }
}
