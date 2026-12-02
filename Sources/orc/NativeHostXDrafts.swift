import Foundation
import OrchestratorShared

/// Native-host routing for the extension's X drafts surface (plus the YouTube
/// download buttons). Each event maps 1:1 to a control command of the same name; only the listed keys are forwarded.
///
/// Media bytes come back in `x_draft_media_chunk` responses — ≤640 KiB raw,
/// base64 in the JSON — so every message stays under Chrome's 1 MB
/// native-messaging cap. The extension streams them over one
/// `connectNative` port, so a video is many messages to ONE host process.
extension NativeHost {
    static let xDraftEvents: [String: [String]] = [
        "x_list_drafts": ["status", "include_posts"],
        "x_get_draft": ["id", "include_content"],
        "x_draft_media_chunk": ["id", "media_id", "offset", "length"],
        "x_draft_mark_posted": ["id", "index", "tweet_id", "url"],
        "x_draft_find_by_tweet": ["tweet_id"],
        "x_article_mark": ["id", "state", "url"],
        // The YouTube buttons (`extension/src/content/youtube.js`).
        "youtube_download": ["url", "format"],
        "youtube_download_status": ["id"],
        "youtube_library": ["url"],
    ]

    static func xDraftRequest(event: String, json: [String: Any]) -> Request? {
        guard let keys = xDraftEvents[event] else { return nil }
        var args: [String: AnyCodable] = [:]
        for key in keys {
            if let v = json[key], !(v is NSNull) { args[key] = AnyCodable(normalizeNumber(v)) }
        }
        return Request(cmd: event, args: args)
    }

    /// JSONSerialization hands numbers over as NSNumber; AnyCodable encodes
    /// Bool / Int / Double only.
    private static func normalizeNumber(_ v: Any) -> Any {
        guard let n = v as? NSNumber else { return v }
        if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
        if n.doubleValue == n.doubleValue.rounded() { return n.intValue }
        return n.doubleValue
    }
}
