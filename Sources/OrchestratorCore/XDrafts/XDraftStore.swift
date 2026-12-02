import Foundation

/// Create, edit and track X drafts: validation, the media library and the
/// database behind one API. Thread-safe (the database locks; the library is
/// plain file I/O on per-draft folders), and called off the main actor
/// because copying a video can take seconds.
public final class XDraftStore: @unchecked Sendable {
    public let database: XDraftDatabase
    public let library: XDraftLibrary
    let lock = NSLock()
    private let clock: @Sendable () -> Date

    public init(database: XDraftDatabase, library: XDraftLibrary, now: @escaping @Sendable () -> Date = { Date() }) {
        self.database = database
        self.library = library
        self.clock = now
    }

    /// Whole seconds: the JSON record stores ISO 8601 without fractions, so
    /// a reload compares equal.
    func now() -> Date {
        Date(timeIntervalSince1970: clock().timeIntervalSince1970.rounded(.down))
    }

    /// The app's store at the default App Support paths.
    public static func openDefault() throws -> XDraftStore {
        XDraftStore(database: try XDraftDatabase(), library: XDraftLibrary())
    }

    // MARK: - Reads

    public func list(status: XDraftStatus? = nil) -> [XDraft] {
        let all = database.all()
        guard let status else { return all }
        return all.filter { $0.status == status }
    }

    public func get(_ id: String) throws -> XDraft {
        guard let d = database.get(id) else { throw XDraftError.notFound(id) }
        return d
    }

    public func find(tweetID: String) -> (draft: XDraft, index: Int)? {
        database.find(tweetID: tweetID)
    }

    public func readChunk(draftID: String, mediaID: String, offset: Int64, length: Int = XDraftLibrary.defaultChunkBytes) throws -> (XDraftMedia, XDraftLibrary.Chunk) {
        let draft = try get(draftID)
        guard let media = draft.allMedia.first(where: { $0.id == mediaID }) else {
            throw XDraftError.invalid(["draft \(draftID) has no media \(mediaID)"])
        }
        return (media, try library.readChunk(draftID: draftID, media: media, offset: offset, length: length))
    }

    // MARK: - Create

    public func create(kind: XDraftKind?, title: String?, posts inputs: [XDraftPostInput], maxChars: Int?,
                       creator: XDraftCreator, projectRoot: String?) throws -> XDraft {
        if kind == .article { throw XDraftError.invalid(["articles are created with x_create_article_draft"]) }
        let limits = XDraftLimits(maxChars: Self.clampMaxChars(maxChars))
        let kind = kind ?? (inputs.count > 1 ? .thread : .post)
        let planned = try plan(kind: kind, inputs: inputs, existing: [], limits: limits, projectRoot: projectRoot)

        lock.lock(); defer { lock.unlock() }
        var id = Self.newID(prefix: "xd_")
        while database.get(id) != nil { id = Self.newID(prefix: "xd_") }
        let posts = try materialize(planned, draftID: id)
        let at = now()
        let draft = XDraft(id: id, kind: kind, title: Self.title(title, posts: posts), posts: posts,
                           maxChars: limits.maxChars, createdBy: creator, createdAt: at, updatedAt: at)
        do { try database.save(draft) } catch {
            library.removeFolder(draftID: id)
            throw error
        }
        return draft
    }

    // MARK: - Update

    public struct Changes: Sendable {
        public var title: String?
        public var kind: XDraftKind?
        public var posts: [XDraftPostInput]?
        public var maxChars: Int?
        /// Forget recorded tweets and go back to `draft`.
        public var resetProgress = false

        public init(title: String? = nil, kind: XDraftKind? = nil, posts: [XDraftPostInput]? = nil, maxChars: Int? = nil, resetProgress: Bool = false) {
            self.title = title
            self.kind = kind
            self.posts = posts
            self.maxChars = maxChars
            self.resetProgress = resetProgress
        }
    }

    public func update(_ id: String, _ changes: Changes, projectRoot: String?) throws -> XDraft {
        lock.lock(); defer { lock.unlock() }
        var draft = try get(id)
        if draft.kind == .article || changes.kind == .article {
            throw XDraftError.invalid(["articles are edited with x_update_article_draft"])
        }
        if changes.resetProgress { draft.posted = [] }
        if (changes.posts != nil || changes.kind != nil), !draft.posted.isEmpty {
            throw XDraftError.invalid(["draft \(id) is \(draft.status.rawValue) (\(draft.posted.count) of \(draft.posts.count) posted); its posts can't change. Pass reset_progress: true to start over."])
        }
        let limits = XDraftLimits(maxChars: changes.maxChars.map { Self.clampMaxChars($0) } ?? draft.maxChars)
        let kind = changes.kind ?? draft.kind
        let inputs = changes.posts ?? draft.posts.map { p in
            XDraftPostInput(text: p.text, media: p.media.map { XDraftMediaInput(existingID: $0.id) })
        }
        let planned = try plan(kind: kind, inputs: inputs, existing: draft.allMedia, limits: limits, projectRoot: projectRoot)
        let posts = try materialize(planned, draftID: id)
        draft.kind = kind
        draft.posts = posts
        draft.maxChars = limits.maxChars
        if let t = changes.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { draft.title = t }
        draft.updatedAt = now()
        try database.save(draft)
        library.prune(draftID: id, keep: draft.allMedia)
        return draft
    }

    // MARK: - Progress

    public func markPosted(_ id: String, index: Int, tweetID: String, url: String?) throws -> XDraft {
        lock.lock(); defer { lock.unlock() }
        var draft = try get(id)
        let link = url.flatMap { $0.isEmpty ? nil : $0 } ?? "https://x.com/i/web/status/\(tweetID)"
        try XDraftProgress.record(XDraftPostedTweet(index: index, tweetID: tweetID, url: link, postedAt: now()), in: &draft)
        draft.updatedAt = now()
        try database.save(draft)
        return draft
    }

    // MARK: - Delete

    public func delete(_ id: String) throws {
        lock.lock(); defer { lock.unlock() }
        _ = try get(id)
        try database.delete(id)
        library.removeFolder(draftID: id)
    }

    // MARK: - Planning

    /// A post whose media is checked but not yet copied.
    struct PlannedPost {
        var text: String
        var media: [PlannedMedia]
    }

    enum PlannedMedia {
        case existing(XDraftMedia)
        case new(XDraftMediaCandidate)

        var type: XDraftMediaType {
            switch self {
            case .existing(let m): return m.type
            case .new(let c): return c.type
            }
        }
    }

    /// Validate everything and report every problem at once.
    func plan(kind: XDraftKind, inputs: [XDraftPostInput], existing: [XDraftMedia], limits: XDraftLimits, projectRoot: String?) throws -> [PlannedPost] {
        var problems = XDraftValidator.checkShape(kind: kind, postCount: inputs.count, limits: limits)
        var out: [PlannedPost] = []
        for (i, input) in inputs.enumerated() {
            let label = inputs.count > 1 ? "post \(i + 1)" : "post"
            var media: [PlannedMedia] = []
            for (j, m) in input.media.enumerated() {
                let mlabel = "\(label) media \(j + 1)"
                if let mid = m.existingID {
                    if let found = existing.first(where: { $0.id == mid }) { media.append(.existing(found)) } else {
                        problems.append("\(mlabel): no media \(mid) in this draft")
                    }
                } else if let path = m.path, !path.trimmingCharacters(in: .whitespaces).isEmpty {
                    switch XDraftValidator.checkFile(XDraftValidator.resolve(path: path, projectRoot: projectRoot), limits: limits, label: mlabel) {
                    case .success(let c): media.append(.new(c))
                    case .failure(.invalid(let p)): problems += p
                    case .failure(let e): problems.append(e.localizedDescription)
                    }
                } else {
                    problems.append("\(mlabel): empty path")
                }
            }
            problems += XDraftValidator.checkMix(input.media.isEmpty ? [] : media.map(\.type), limits: limits, label: label)
            problems += XDraftValidator.checkText(input.text, hasMedia: !input.media.isEmpty, limits: limits, label: label)
            out.append(PlannedPost(text: input.text, media: media))
        }
        if !problems.isEmpty { throw XDraftError.invalid(problems) }
        return out
    }

    /// Copy new files into the library. On failure, the files copied by
    /// this call are removed again.
    private func materialize(_ planned: [PlannedPost], draftID: String) throws -> [XDraftPost] {
        var copied: [URL] = []
        do {
            return try planned.map { p in
                XDraftPost(text: p.text, media: try p.media.map { m in
                    switch m {
                    case .existing(let e): return e
                    case .new(let c):
                        let media = try library.importFile(c, draftID: draftID, mediaID: Self.newID(prefix: "m_"))
                        copied.append(library.url(draftID: draftID, media: media))
                        return media
                    }
                })
            }
        } catch {
            for url in copied { try? FileManager.default.removeItem(at: url) }
            throw XDraftError.storage("copying media failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Helpers

    static func clampMaxChars(_ v: Int?) -> Int {
        guard let v, v > 0 else { return XDraftLimits.defaultMaxChars() }
        return min(v, XDraftLimits.premiumMaxChars)
    }

    static func title(_ given: String?, posts: [XDraftPost]) -> String {
        if let t = given?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        let first = posts.first?.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = first.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Untitled draft" }
        return trimmed.count > 48 ? String(trimmed.prefix(47)) + "…" : trimmed
    }

    static func newID(prefix: String) -> String {
        prefix + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
    }
}
