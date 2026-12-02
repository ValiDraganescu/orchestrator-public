import Foundation

/// What one `grok -p --output-format streaming-messages-json` run produced,
/// read back from its NDJSON stream (Anthropic Messages wire format).
///
/// The final `result` event carries the answer, session id and cost. The
/// research trail comes from the frames before it:
/// - web search: inline `server_tool_use` blocks named `web_search`
///   (`input.query`);
/// - page fetch: a `tool_use` named `web_fetch` (`input.url`);
/// - X: a generic `tool_use` (`input.variant: "XSearch"`) whose
///   `tool_result` content is a JSON string naming the real tool
///   (`x_keyword_search`, `x_semantic_search`, `x_thread_fetch`, …) and its
///   JSON-encoded `input`.
public struct AskGrokAnswer: Equatable {
    public var text: String = ""
    public var sessionID: String?
    public var isError = false
    public var costUSD: Double?
    public var durationMS: Int?
    public var turns: Int?
    /// One line per search or fetch, in order: `web_search: <query>`,
    /// `web_fetch: <url>`, `x_keyword_search: <query>`.
    public var trail: [String] = []
    public var webSearches = 0
    public var webFetches = 0
    public var xSearches = 0

    /// `https://x.com/<user>/status/<id>` links in the answer, deduplicated
    /// in order of appearance.
    public var xPostLinks: [String] {
        let pattern = #"https?://(?:www\.)?(?:x|twitter)\.com/[A-Za-z0-9_]+/status/[0-9]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var seen = Set<String>()
        return regex.matches(in: text, range: range).compactMap { m in
            guard let r = Range(m.range, in: text) else { return nil }
            let link = String(text[r])
            return seen.insert(link).inserted ? link : nil
        }
    }

    /// Nil when the stream never reached a `result` event (Grok was killed
    /// or crashed before answering).
    public static func parse(ndjson: String) -> AskGrokAnswer? {
        var answer = AskGrokAnswer()
        var finished = false
        for line in ndjson.split(whereSeparator: \.isNewline) {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            switch event["type"] as? String {
            case "assistant":
                for block in blocks(event) { answer.noteToolUse(block) }
            case "user":
                for block in blocks(event) where block["type"] as? String == "tool_result" {
                    answer.noteToolResult(block)
                }
            case "result":
                finished = true
                answer.text = event["result"] as? String ?? ""
                answer.sessionID = event["session_id"] as? String
                answer.isError = event["is_error"] as? Bool ?? false
                answer.costUSD = (event["total_cost_usd"] as? NSNumber)?.doubleValue
                answer.durationMS = (event["duration_ms"] as? NSNumber)?.intValue
                answer.turns = (event["num_turns"] as? NSNumber)?.intValue
            default:
                continue
            }
        }
        return finished ? answer : nil
    }

    private static func blocks(_ event: [String: Any]) -> [[String: Any]] {
        (event["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
    }

    private mutating func noteToolUse(_ block: [String: Any]) {
        let input = block["input"] as? [String: Any] ?? [:]
        switch (block["type"] as? String, block["name"] as? String) {
        case ("server_tool_use", "web_search"?):
            webSearches += 1
            trail.append("web_search: \(input["query"] as? String ?? "")")
        case ("tool_use", "web_fetch"?):
            webFetches += 1
            trail.append("web_fetch: \(input["url"] as? String ?? "")")
        default:
            break
        }
    }

    private mutating func noteToolResult(_ block: [String: Any]) {
        guard let content = block["content"] as? String,
              let payload = try? JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any],
              let name = payload["name"] as? String, name.hasPrefix("x_") else { return }
        xSearches += 1
        var detail = ""
        if let raw = payload["input"] as? String,
           let input = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] {
            detail = input["query"] as? String ?? (input["post_id"] as? String).map { "post \($0)" } ?? ""
        }
        trail.append("\(name): \(detail)")
    }
}
