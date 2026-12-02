import Foundation

// X drafts: posts and threads an agent writes for x.com, which the browser
// extension fills into x.com's composer. Posting stays manual. See CLAUDE.md
// in this folder.

public enum XDraftKind: String, Codable, Sendable, CaseIterable {
    case post
    case thread
    /// A long-form X Article (`XDraft.article`); `posts` stays empty.
    case article
}

/// Posts and threads: `draft` → `posting` (k of n posts recorded) →
/// `posted` (all n). Articles: `draft` → `loaded` (in x.com's article
/// editor) → `published`.
public enum XDraftStatus: String, Codable, Sendable, CaseIterable {
    case draft
    case posting
    case posted
    case loaded
    case published
}

public enum XDraftMediaType: String, Codable, Sendable {
    case image
    case gif
    case video
}

/// One file in the drafts library, copied from the path the agent gave.
public struct XDraftMedia: Codable, Equatable, Sendable {
    /// `m_<8hex>`, unique inside its draft.
    public var id: String
    /// Original file name, shown in the extension.
    public var name: String
    public var type: XDraftMediaType
    public var mime: String
    public var bytes: Int64
    /// File name inside the draft's library folder.
    public var file: String
    /// The path the agent passed (provenance only; the copy is what's used).
    public var sourcePath: String

    public init(id: String, name: String, type: XDraftMediaType, mime: String, bytes: Int64, file: String, sourcePath: String) {
        self.id = id
        self.name = name
        self.type = type
        self.mime = mime
        self.bytes = bytes
        self.file = file
        self.sourcePath = sourcePath
    }
}

public struct XDraftPost: Codable, Equatable, Sendable {
    public var text: String
    public var media: [XDraftMedia]

    public init(text: String, media: [XDraftMedia] = []) {
        self.text = text
        self.media = media
    }
}

/// A post of the draft that went out on x.com, recorded by the extension.
public struct XDraftPostedTweet: Codable, Equatable, Sendable {
    /// Index into `XDraft.posts` (0-based).
    public var index: Int
    public var tweetID: String
    public var url: String
    public var postedAt: Date

    public init(index: Int, tweetID: String, url: String, postedAt: Date) {
        self.index = index
        self.tweetID = tweetID
        self.url = url
        self.postedAt = postedAt
    }
}

/// Who created the draft. Every field is optional: a draft can come from a
/// plain socket client with no session.
public struct XDraftCreator: Codable, Equatable, Sendable {
    /// `name:<8hex>` (ControlServer.managerAddress) or "agent".
    public var address: String
    public var sessionID: String?
    public var agentTitle: String?
    public var projectID: String?
    public var projectName: String?

    public init(address: String = "agent", sessionID: String? = nil, agentTitle: String? = nil, projectID: String? = nil, projectName: String? = nil) {
        self.address = address
        self.sessionID = sessionID
        self.agentTitle = agentTitle
        self.projectID = projectID
        self.projectName = projectName
    }
}

public struct XDraft: Codable, Equatable, Sendable {
    /// `xd_<8hex>`.
    public var id: String
    public var kind: XDraftKind
    public var title: String
    public var posts: [XDraftPost]
    /// Post length limit this draft was validated against.
    public var maxChars: Int
    public var createdBy: XDraftCreator
    public var createdAt: Date
    public var updatedAt: Date
    /// Sorted by index, at most one entry per index.
    public var posted: [XDraftPostedTweet]
    /// Set for `kind == .article`.
    public var article: XDraftArticle?

    public init(id: String, kind: XDraftKind, title: String, posts: [XDraftPost], maxChars: Int,
                createdBy: XDraftCreator, createdAt: Date, updatedAt: Date, posted: [XDraftPostedTweet] = [],
                article: XDraftArticle? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.posts = posts
        self.maxChars = maxChars
        self.createdBy = createdBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.posted = posted
        self.article = article
    }

    public var status: XDraftStatus {
        if let article { return article.status }
        return XDraftProgress.status(postedCount: posted.count, total: posts.count)
    }

    /// Index of the first post not yet recorded as posted, nil when done.
    public var nextIndex: Int? {
        let done = Set(posted.map(\.index))
        return posts.indices.first { !done.contains($0) }
    }

    /// The most recently posted tweet in thread order — what the next post
    /// replies to.
    public var lastPosted: XDraftPostedTweet? { posted.max { $0.index < $1.index } }

    public var allMedia: [XDraftMedia] { posts.flatMap(\.media) + (article?.allMedia ?? []) }
}

public enum XDraftProgress {
    public static func status(postedCount: Int, total: Int) -> XDraftStatus {
        if postedCount <= 0 { return .draft }
        return postedCount >= total ? .posted : .posting
    }

    /// Record one posted tweet. Idempotent for the same (index, tweet id);
    /// a different tweet id for an already-recorded index replaces it (the
    /// user deleted and re-posted). Throws on an index out of range.
    public static func record(_ tweet: XDraftPostedTweet, in draft: inout XDraft) throws {
        guard draft.posts.indices.contains(tweet.index) else {
            throw XDraftError.invalid(["post index \(tweet.index + 1) is out of range (draft has \(draft.posts.count) posts)"])
        }
        guard !tweet.tweetID.isEmpty, tweet.tweetID.allSatisfy(\.isNumber) else {
            throw XDraftError.invalid(["tweet_id must be a numeric x.com post id"])
        }
        if let existing = draft.posted.firstIndex(where: { $0.index == tweet.index }) {
            if draft.posted[existing].tweetID == tweet.tweetID { return }
            draft.posted[existing] = tweet
        } else {
            draft.posted.append(tweet)
        }
        draft.posted.sort { $0.index < $1.index }
    }
}

public enum XDraftError: Error, LocalizedError, Equatable {
    /// Validation failures, one line each, all reported at once.
    case invalid([String])
    case notFound(String)
    case storage(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let problems):
            return problems.count == 1 ? problems[0] : "Draft rejected:\n" + problems.map { "- \($0)" }.joined(separator: "\n")
        case .notFound(let id): return "No X draft with id \(id)."
        case .storage(let msg): return "X drafts storage: \(msg)"
        }
    }
}
