import Foundation

/// Comments on a feature: `features/<feature>/comments.json`, in the shape the Node app wrote.
///
///     { "comments": [ { id, at, author, anchor, body, status: "open"|"resolved", replies: [ { at, author, body } ] } ] }
///
/// A file is rewritten with its keys in their order and any field this type doesn't know left
/// in place, so an existing file reads and writes back unchanged.
public struct CommentStore: Sendable {
    /// The author of the operator's comments and replies.
    public static let operatorAuthor = "you"
    /// The default author of an agent's reply.
    public static let agentAuthor = "Claude"
    /// The longest comment or reply, in characters.
    public static let maxBody = 4000

    public let docs: URL

    public init(docs: URL) {
        self.docs = docs
    }

    /// `features/<feature>/comments.json`. Throws on an id that isn't kebab-case.
    public func file(feature: String) throws -> URL {
        try FeatureCatalog(docs: docs).folder(of: feature).appendingPathComponent(FeatureCatalog.commentsFile)
    }

    // MARK: Read

    /// A feature's comments, oldest first; `openOnly` leaves the resolved ones out. A missing
    /// or unreadable file has none. Throws when the feature has no folder.
    public func list(feature: String, openOnly: Bool = false) throws -> [DocComment] {
        let comments = Self.read(try existingFile(feature)).map(DocComment.init)
        return openOnly ? comments.filter(\.isOpen) : comments
    }

    // MARK: Write

    /// Adds the operator's comment. The body is trimmed; empty or longer than `maxBody` is refused.
    @discardableResult
    public func add(feature: String, anchor: CommentAnchor = CommentAnchor(), body: String, author: String = CommentStore.operatorAuthor, now: Date = Date()) throws -> DocComment {
        let text = DocsText.trim(body)
        guard !text.isEmpty else { throw DocsModelError.emptyBody }
        guard text.utf16.count <= Self.maxBody else { throw DocsModelError.bodyTooLong }
        return try mutate(feature) { comments in
            let last = comments.map { Int($0["id"]?.string?.dropFirst() ?? "") ?? 0 }.max() ?? 0
            var anchorMembers: [OrderedJSON.Member] = []
            let fields: [(String, String?, Int)] = [
                ("tab", anchor.tab, 80), ("label", anchor.label, 200), ("heading", anchor.heading, 120),
                ("text", anchor.text, 300), ("screen", anchor.screen, 200), ("selector", anchor.selector, 400),
            ]
            for (key, value, limit) in fields {
                if let value { anchorMembers.append(.init(key: key, value: .string(Self.clip(value, limit)))) }
            }
            let comment = OrderedJSON.object([
                .init(key: "id", value: .string("c\(last + 1)")),
                .init(key: "at", value: .string(Self.stamp(now))),
                .init(key: "author", value: .string(author)),
                .init(key: "anchor", value: .object(anchorMembers)),
                .init(key: "body", value: .string(text)),
                .init(key: "status", value: .string(DocComment.Status.open.rawValue)),
                .init(key: "replies", value: .array([])),
            ])
            comments.append(comment)
            return DocComment(comment)
        }
    }

    /// Adds a reply; `resolve` also settles the comment. The text is trimmed and cut at `maxBody`.
    /// - `author`: `CommentStore.operatorAuthor` for the operator, else the agent's name.
    @discardableResult
    public func reply(feature: String, id: String, text: String, author: String = CommentStore.agentAuthor, resolve: Bool = false, now: Date = Date()) throws -> DocComment {
        let body = DocsText.trim(text)
        guard !body.isEmpty else { throw DocsModelError.emptyBody }
        return try update(feature, id) { comment in
            var replies = comment["replies"]?.array ?? []
            replies.append(.object([
                .init(key: "at", value: .string(Self.stamp(now))),
                .init(key: "author", value: .string(author)),
                .init(key: "body", value: .string(Self.clip(body, Self.maxBody))),
            ]))
            comment["replies"] = .array(replies)
            if resolve { comment["status"] = .string(DocComment.Status.resolved.rawValue) }
        }
    }

    /// Settles a comment.
    @discardableResult
    public func resolve(feature: String, id: String) throws -> DocComment {
        try update(feature, id) { $0["status"] = .string(DocComment.Status.resolved.rawValue) }
    }

    /// Opens a settled comment again.
    @discardableResult
    public func reopen(feature: String, id: String) throws -> DocComment {
        try update(feature, id) { $0["status"] = .string(DocComment.Status.open.rawValue) }
    }

    /// Removes a comment and its replies.
    public func delete(feature: String, id: String) throws {
        try mutate(feature) { comments in
            guard let index = comments.firstIndex(where: { $0["id"]?.string == id }) else {
                throw DocsModelError.noComment(feature: feature, id: id)
            }
            comments.remove(at: index)
        }
    }

    // MARK: File

    // One writer at a time in this process, so two changes never read the same file and drop one.
    private static let lock = NSLock()

    private func existingFile(_ feature: String) throws -> URL {
        try FeatureCatalog(docs: docs).existingFolder(of: feature).appendingPathComponent(FeatureCatalog.commentsFile)
    }

    private static func read(_ file: URL) -> [OrderedJSON] {
        guard let text = DocsText.read(file), let root = OrderedJSON.parse(text) else { return [] }
        return root["comments"]?.array ?? []
    }

    private func update(_ feature: String, _ id: String, _ change: (inout OrderedJSON) -> Void) throws -> DocComment {
        try mutate(feature) { comments in
            guard let index = comments.firstIndex(where: { $0["id"]?.string == id }) else {
                throw DocsModelError.noComment(feature: feature, id: id)
            }
            change(&comments[index])
            return DocComment(comments[index])
        }
    }

    // Reads, changes, and writes to a temporary file that is then renamed over the old one, so
    // a reader never sees half a file.
    @discardableResult
    private func mutate<T>(_ feature: String, _ change: (inout [OrderedJSON]) throws -> T) throws -> T {
        let file = try existingFile(feature)
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var comments = Self.read(file)
        let result = try change(&comments)
        let text = OrderedJSON.object([.init(key: "comments", value: .array(comments))]).printed() + "\n"
        try Data(text.utf8).write(to: file, options: .atomic)
        return result
    }

    // MARK: Values

    // The first `limit` UTF-16 units, as JavaScript's `slice(0, limit)`, never half a character.
    private static func clip(_ value: String, _ limit: Int) -> String {
        guard value.utf16.count > limit else { return value }
        var out = ""
        var used = 0
        for character in value {
            let size = character.utf16.count
            if used + size > limit { break }
            out.append(character)
            used += size
        }
        return out
    }

    /// `2026-11-07T23:07:51.461Z`, as JavaScript's `toISOString()`: UTC, milliseconds cut, not rounded.
    static func stamp(_ date: Date) -> String {
        let milliseconds = Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
        let seconds = Int64((Double(milliseconds) / 1000).rounded(.down))
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        whole.timeZone = TimeZone(identifier: "UTC")
        let text = whole.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
        return String(text.dropLast()) + String(format: ".%03lldZ", milliseconds - seconds * 1000)
    }

    static func date(_ stamp: String) -> Date? {
        if let date = formatter().date(from: stamp) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: stamp)
    }

    private static func formatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }
}
