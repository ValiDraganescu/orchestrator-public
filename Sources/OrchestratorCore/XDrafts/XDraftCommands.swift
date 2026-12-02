import Foundation
import OrchestratorShared

/// Control-socket handlers for X drafts. `ControlServer` resolves the caller
/// (agent address, project root for relative media paths) and hands over.
///
/// Agent surface (also MCP tools in `orc mcp`): `x_create_draft`,
/// `x_update_draft`, `x_list_drafts`, `x_get_draft`, `x_delete_draft`, and
/// for articles `x_create_article_draft`, `x_update_article_draft`
/// (`XDraftCommands+Article.swift`).
/// Extension surface (socket-only, reached through the native host):
/// `x_draft_media_chunk`, `x_draft_mark_posted`, `x_draft_find_by_tweet`,
/// `x_article_mark`.
/// Agents don't get mark-posted: only an observed x.com post may advance
/// progress.
public enum XDraftCommands {
    public static let agentCommands: Set<String> = ["x_create_draft", "x_update_draft", "x_list_drafts", "x_get_draft", "x_delete_draft",
                                                    "x_create_article_draft", "x_update_article_draft"]
    public static let extensionCommands: Set<String> = ["x_draft_media_chunk", "x_draft_mark_posted", "x_draft_find_by_tweet", "x_article_mark"]
    public static var commands: Set<String> { agentCommands.union(extensionCommands) }

    public struct Caller: Sendable {
        public var creator: XDraftCreator
        public var projectRoot: String?

        public init(creator: XDraftCreator = XDraftCreator(), projectRoot: String? = nil) {
            self.creator = creator
            self.projectRoot = projectRoot
        }
    }

    /// Runs off the main actor: copying a video into the library can take
    /// seconds.
    public static func execute(_ cmd: String, args: [String: AnyCodable]?, caller: Caller, store: XDraftStore) async throws -> AnyCodable {
        let raw = (args ?? [:]).mapValues(\.value)
        return try await Task.detached(priority: .userInitiated) {
            do {
                return AnyCodable(try run(cmd, args: raw, caller: caller, store: store))
            } catch let e as XDraftError {
                throw CommandError(e.localizedDescription)
            }
        }.value
    }

    static func run(_ cmd: String, args: [String: Any], caller: Caller, store: XDraftStore) throws -> [String: Any] {
        if let result = try runArticle(cmd, args: args, caller: caller, store: store) { return result }
        switch cmd {
        case "x_create_draft":
            guard let posts = try postInputs(args["posts"]) else { throw XDraftError.invalid(["posts required: [{text, media?: [path…]}]"]) }
            let draft = try store.create(kind: try kind(args["kind"]), title: args["title"] as? String, posts: posts,
                                         maxChars: number(args["max_chars"]), creator: caller.creator, projectRoot: caller.projectRoot)
            let media = draft.allMedia.count
            return ["draft": draftDict(draft, full: true),
                    "message": "Draft \(draft.id) saved · \(draft.posts.count) post\(draft.posts.count == 1 ? "" : "s")" +
                        (media > 0 ? " · \(media) media copied into the drafts library" : "") +
                        ". It shows up in the x.com composer under “Orchestrator drafts”; the user posts it."]

        case "x_update_draft":
            let id = try requiredID(args)
            var changes = XDraftStore.Changes()
            changes.title = args["title"] as? String
            changes.kind = try kind(args["kind"])
            changes.posts = try postInputs(args["posts"])
            changes.maxChars = number(args["max_chars"])
            changes.resetProgress = args["reset_progress"] as? Bool ?? false
            let draft = try store.update(id, changes, projectRoot: caller.projectRoot)
            return ["draft": draftDict(draft, full: true)]

        case "x_list_drafts":
            var status: XDraftStatus?
            if let s = args["status"] as? String, !s.isEmpty {
                guard let parsed = XDraftStatus(rawValue: s) else {
                    throw XDraftError.invalid(["status must be draft, posting, posted, loaded or published"])
                }
                status = parsed
            }
            let drafts = store.list(status: status)
            return ["drafts": drafts.map { draftDict($0, full: args["include_posts"] as? Bool ?? false) }, "count": drafts.count]

        case "x_get_draft":
            return ["draft": draftDict(try store.get(try requiredID(args)), full: true,
                                       includeContent: args["include_content"] as? Bool ?? false)]

        case "x_delete_draft":
            let id = try requiredID(args)
            try store.delete(id)
            return ["deleted": true, "id": id]

        case "x_draft_media_chunk":
            let id = try requiredID(args)
            guard let mediaID = args["media_id"] as? String, !mediaID.isEmpty else { throw XDraftError.invalid(["media_id required"]) }
            let offset = Int64(number(args["offset"]) ?? 0)
            let length = number(args["length"]) ?? XDraftLibrary.defaultChunkBytes
            let (media, chunk) = try store.readChunk(draftID: id, mediaID: mediaID, offset: offset, length: length)
            return ["id": id, "media_id": mediaID, "name": media.name, "mime": media.mime, "type": media.type.rawValue,
                    "offset": Int(chunk.offset), "length": chunk.data.count, "total": Int(chunk.total), "done": chunk.done,
                    "data_b64": chunk.data.base64EncodedString()]

        case "x_draft_mark_posted":
            let id = try requiredID(args)
            guard let index = number(args["index"]) else { throw XDraftError.invalid(["index required (0-based post index)"]) }
            guard let tweetID = args["tweet_id"] as? String, !tweetID.isEmpty else { throw XDraftError.invalid(["tweet_id required"]) }
            let draft = try store.markPosted(id, index: index, tweetID: tweetID, url: args["url"] as? String)
            return ["draft": draftDict(draft, full: true)]

        case "x_draft_find_by_tweet":
            guard let tweetID = args["tweet_id"] as? String, !tweetID.isEmpty else { throw XDraftError.invalid(["tweet_id required"]) }
            guard let hit = store.find(tweetID: tweetID) else { return ["found": false] }
            return ["found": true, "index": hit.index, "draft": draftDict(hit.draft, full: true)]

        default:
            throw XDraftError.invalid(["unknown X drafts command \(cmd)"])
        }
    }

    // MARK: - Argument parsing

    static func requiredID(_ args: [String: Any]) throws -> String {
        guard let id = (args["id"] as? String)?.trimmingCharacters(in: .whitespaces), !id.isEmpty else {
            throw XDraftError.invalid(["id required"])
        }
        return id
    }

    static func kind(_ v: Any?) throws -> XDraftKind? {
        guard let s = v as? String, !s.isEmpty else { return nil }
        guard let k = XDraftKind(rawValue: s.lowercased()) else { throw XDraftError.invalid(["kind must be post or thread (articles: x_create_article_draft)"]) }
        return k
    }

    static func number(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(s) }
        return nil
    }

    /// `[{text, media?: ["path" | {path} | {id}]}]`; a bare string is a
    /// text-only post. nil when absent.
    static func postInputs(_ v: Any?) throws -> [XDraftPostInput]? {
        guard let v, !(v is NSNull) else { return nil }
        guard let arr = v as? [Any] else { throw XDraftError.invalid(["posts must be an array"]) }
        return try arr.enumerated().map { i, item in
            if let s = item as? String { return XDraftPostInput(text: s) }
            guard let obj = item as? [String: Any] else { throw XDraftError.invalid(["post \(i + 1) must be an object {text, media}"]) }
            let text = obj["text"] as? String ?? ""
            let mediaRaw = obj["media"] as? [Any] ?? []
            let media: [XDraftMediaInput] = try mediaRaw.enumerated().map { j, m in
                if let s = m as? String {
                    return s.hasPrefix("m_") && !s.contains("/") && !s.contains(".") ? XDraftMediaInput(existingID: s) : XDraftMediaInput(path: s)
                }
                if let o = m as? [String: Any] {
                    if let id = o["id"] as? String, !id.isEmpty { return XDraftMediaInput(existingID: id) }
                    if let p = o["path"] as? String { return XDraftMediaInput(path: p) }
                }
                throw XDraftError.invalid(["post \(i + 1) media \(j + 1) must be a path string, {path} or {id}"])
            }
            return XDraftPostInput(text: text, media: media)
        }
    }

    // MARK: - Wire shape

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func draftDict(_ d: XDraft, full: Bool, includeContent: Bool = false) -> [String: Any] {
        let media = d.allMedia
        var dict: [String: Any] = [
            "id": d.id,
            "kind": d.kind.rawValue,
            "title": d.title,
            "status": d.status.rawValue,
            "post_count": d.posts.count,
            "posted_count": d.posted.count,
            "max_chars": d.maxChars,
            "created_at": iso.string(from: d.createdAt),
            "created_at_unix": Int(d.createdAt.timeIntervalSince1970),
            "updated_at": iso.string(from: d.updatedAt),
            "created_by": creatorDict(d.createdBy),
            "media_summary": [
                "images": media.filter { $0.type == .image }.count,
                "gifs": media.filter { $0.type == .gif }.count,
                "videos": media.filter { $0.type == .video }.count,
            ],
            "preview": String((d.article.map(articlePreview) ?? d.posts.first?.text ?? "").prefix(280)),
            "posted": d.posted.map { t -> [String: Any] in
                ["index": t.index, "number": t.index + 1, "tweet_id": t.tweetID, "url": t.url, "posted_at": iso.string(from: t.postedAt)]
            },
        ]
        if let next = d.nextIndex { dict["next_index"] = next }
        if let last = d.lastPosted { dict["last_posted_url"] = last.url; dict["last_posted_tweet_id"] = last.tweetID }
        if d.status == .posting { dict["progress"] = "\(d.posted.count) of \(d.posts.count) posted" }
        if let a = d.article {
            dict["article"] = articleDict(a, full: full, includeContent: includeContent)
            dict.removeValue(forKey: "max_chars")
        }
        if full {
            dict["posts"] = d.posts.enumerated().map { i, p -> [String: Any] in
                [
                    "index": i,
                    "number": i + 1,
                    "text": p.text,
                    "chars": XDraftValidator.weightedLength(p.text),
                    "media": p.media.map { m -> [String: Any] in
                        ["id": m.id, "name": m.name, "type": m.type.rawValue, "mime": m.mime, "bytes": Int(m.bytes), "source_path": m.sourcePath]
                    },
                ]
            }
        }
        return dict
    }

    static func creatorDict(_ c: XDraftCreator) -> [String: Any] {
        var d: [String: Any] = ["address": c.address]
        if let v = c.agentTitle { d["agent"] = v }
        if let v = c.sessionID { d["session_id"] = v }
        if let v = c.projectName { d["project"] = v }
        if let v = c.projectID { d["project_id"] = v }
        return d
    }
}
