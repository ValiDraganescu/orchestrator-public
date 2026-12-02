import Foundation

/// X's posting limits, checked when a draft is saved so the user never finds
/// out in x.com's composer.
public struct XDraftLimits: Equatable, Sendable {
    /// Weighted characters per post. 280 for a standard account; Premium
    /// accounts may post longer, so it is a per-draft parameter
    /// (`max_chars`) with a user default (`XDraftLimits.maxCharsDefaultsKey`).
    public var maxChars: Int
    public var maxImagesPerPost = 4
    public var maxImageBytes: Int64 = 5 * 1024 * 1024
    public var maxGIFBytes: Int64 = 15 * 1024 * 1024
    public var maxVideoBytes: Int64 = 512 * 1024 * 1024
    public var maxPosts = 25

    public static let standardMaxChars = 280
    /// Hard ceiling for `max_chars` (Premium long posts).
    public static let premiumMaxChars = 25_000
    public static let maxCharsDefaultsKey = "xDraftsMaxPostLength"

    public init(maxChars: Int = XDraftLimits.defaultMaxChars()) {
        self.maxChars = maxChars
    }

    /// The user's default, else 280.
    public static func defaultMaxChars(_ defaults: UserDefaults = .standard) -> Int {
        let v = defaults.integer(forKey: maxCharsDefaultsKey)
        return v > 0 ? min(v, premiumMaxChars) : standardMaxChars
    }
}

/// A media file as the agent named it, before it is copied.
public struct XDraftMediaInput: Equatable, Sendable {
    /// An absolute path, or one relative to the caller's project root.
    public var path: String?
    /// An existing library media id (`m_…`) of the draft being updated.
    public var existingID: String?

    public init(path: String? = nil, existingID: String? = nil) {
        self.path = path
        self.existingID = existingID
    }
}

public struct XDraftPostInput: Equatable, Sendable {
    public var text: String
    public var media: [XDraftMediaInput]

    public init(text: String, media: [XDraftMediaInput] = []) {
        self.text = text
        self.media = media
    }
}

/// A media file that passed validation and is ready to copy.
public struct XDraftMediaCandidate: Equatable, Sendable {
    public var url: URL
    public var type: XDraftMediaType
    public var mime: String
    public var bytes: Int64
}

public enum XDraftValidator {
    public static let allowedExtensions: [String: (XDraftMediaType, String)] = [
        "jpg": (.image, "image/jpeg"),
        "jpeg": (.image, "image/jpeg"),
        "png": (.image, "image/png"),
        "webp": (.image, "image/webp"),
        "gif": (.gif, "image/gif"),
        "mp4": (.video, "video/mp4"),
        "m4v": (.video, "video/mp4"),
        "mov": (.video, "video/quicktime"),
    ]

    /// Resolve an agent-supplied path: `~` expands, a relative path is taken
    /// against `projectRoot`.
    public static func resolve(path raw: String, projectRoot: String?) -> URL {
        let expanded = (raw as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded).standardizedFileURL }
        let base = projectRoot ?? FileManager.default.currentDirectoryPath
        return URL(fileURLWithPath: base).appendingPathComponent(expanded).standardizedFileURL
    }

    /// Check one file: exists, regular file, allowed type, within size.
    public static func checkFile(_ url: URL, limits: XDraftLimits, label: String) -> Result<XDraftMediaCandidate, XDraftError> {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return .failure(.invalid(["\(label): file not found at \(url.path)"]))
        }
        if isDir.boolValue { return .failure(.invalid(["\(label): \(url.path) is a directory"])) }
        let ext = url.pathExtension.lowercased()
        guard let (type, mime) = allowedExtensions[ext] else {
            return .failure(.invalid(["\(label): \(url.lastPathComponent) has type .\(ext); X accepts jpg, png, webp, gif, mp4, mov"]))
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        if size <= 0 { return .failure(.invalid(["\(label): \(url.lastPathComponent) is empty"])) }
        let cap: Int64 = type == .video ? limits.maxVideoBytes : (type == .gif ? limits.maxGIFBytes : limits.maxImageBytes)
        if size > cap {
            return .failure(.invalid(["\(label): \(url.lastPathComponent) is \(formatBytes(size)); X allows \(formatBytes(cap)) for \(type.rawValue == "gif" ? "a GIF" : "an \(type.rawValue)")"]))
        }
        return .success(XDraftMediaCandidate(url: url, type: type, mime: mime, bytes: size))
    }

    /// Mix rule per post: up to 4 images, OR exactly 1 video, OR 1 GIF.
    public static func checkMix(_ types: [XDraftMediaType], limits: XDraftLimits, label: String) -> [String] {
        let videos = types.filter { $0 == .video }.count
        let gifs = types.filter { $0 == .gif }.count
        if videos > 0, types.count > 1 { return ["\(label): a video must be the only media in its post (X allows 4 images or 1 video)"] }
        if gifs > 0, types.count > 1 { return ["\(label): a GIF must be the only media in its post"] }
        if types.count > limits.maxImagesPerPost { return ["\(label): \(types.count) images; X allows at most \(limits.maxImagesPerPost) per post"] }
        return []
    }

    public static func checkText(_ text: String, hasMedia: Bool, limits: XDraftLimits, label: String) -> [String] {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !hasMedia {
            return ["\(label): needs text or media"]
        }
        let length = weightedLength(text)
        if length > limits.maxChars {
            return ["\(label): \(length) characters as X counts them; the limit is \(limits.maxChars) (pass max_chars for a Premium account)"]
        }
        return []
    }

    public static func checkShape(kind: XDraftKind, postCount: Int, limits: XDraftLimits) -> [String] {
        if postCount == 0 { return ["a draft needs at least one post"] }
        if kind == .post, postCount > 1 { return ["kind 'post' takes exactly one post; use kind 'thread' for \(postCount)"] }
        if postCount > limits.maxPosts { return ["\(postCount) posts; a thread draft holds at most \(limits.maxPosts)"] }
        return []
    }

    // MARK: - Weighted length (twitter-text v3)

    /// Every URL counts as 23 (t.co wrapping).
    public static let urlWeight = 23
    private static let urlPattern = try! NSRegularExpression(pattern: #"(?i)\b(?:https?://|www\.)[^\s]+"#)

    /// Length as X counts it: Latin and common punctuation weigh 1, other
    /// scripts (CJK…) and emoji weigh 2, URLs weigh 23.
    public static func weightedLength(_ text: String) -> Int {
        let ns = text as NSString
        var total = 0
        var cursor = 0
        for m in urlPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            total += weight(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            total += urlWeight
            cursor = m.range.location + m.range.length
        }
        total += weight(ns.substring(from: cursor))
        return total
    }

    private static func weight(_ s: String) -> Int {
        var n = 0
        for ch in s {
            if isEmoji(ch) { n += 2; continue }
            for scalar in ch.unicodeScalars { n += lightRange(scalar.value) ? 1 : 2 }
        }
        return n
    }

    private static func isEmoji(_ ch: Character) -> Bool {
        guard let first = ch.unicodeScalars.first else { return false }
        if first.properties.isEmojiPresentation { return true }
        return first.properties.isEmoji && ch.unicodeScalars.count > 1 && first.value > 0xFF
    }

    private static func lightRange(_ v: UInt32) -> Bool {
        (0...4351).contains(v) || (8192...8205).contains(v) || (8208...8223).contains(v) || (8242...8247).contains(v)
    }

    static func formatBytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .binary)
    }
}
