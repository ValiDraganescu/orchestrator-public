import Foundation

/// The images (or videos) one `grok -p --tools …` run produced, read back
/// from its NDJSON stream (Anthropic Messages wire format). `grok_video`
/// (GrokVideo/) reads the same shapes for `image_to_video` /
/// `reference_to_video`, whose results are `{"type":"ImageToVideo",…,"path":…}`.
///
/// Each `tool_use` named `image_gen` / `image_edit` carries the prompt Grok
/// actually sent (`input.prompt`, `input.aspect_ratio`, `input.image` for
/// references); its `tool_result` content is a JSON string — either
/// `{"type":"ImageGen"|"ImageEdit","path":"<abs>/images/N.jpg",…}` or
/// `{"error":"tool_execution_failed","message":"… HTTP 429 …"}` (Imagine is
/// sometimes at capacity; Grok retries on its own).
public struct GrokImageRun: Equatable {
    public struct Image: Equatable {
        /// `image_gen`, `image_edit`, `image_to_video` or `reference_to_video`.
        public var tool: String
        /// Where Grok saved it (`~/.grok/sessions/<cwd>/<session>/images/N.jpg`).
        public var path: String
        public var prompt: String
        public var aspectRatio: String?
        public var references: [String]
    }

    public var images: [Image] = []
    /// One line per failed image call: `image_gen: <message>`.
    public var failures: [String] = []

    public static let imageTools: Set<String> = ["image_gen", "image_edit"]

    public static func parse(ndjson: String, tools: Set<String> = imageTools) -> GrokImageRun {
        var run = GrokImageRun()
        var calls: [String: (tool: String, input: [String: Any])] = [:]
        for line in ndjson.split(whereSeparator: \.isNewline) {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let blocks = (event["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            for block in blocks {
                switch block["type"] as? String {
                case "tool_use":
                    guard let id = block["id"] as? String, let name = block["name"] as? String,
                          tools.contains(name) else { continue }
                    calls[id] = (name, block["input"] as? [String: Any] ?? [:])
                case "tool_result":
                    guard let id = block["tool_use_id"] as? String, let call = calls[id] else { continue }
                    run.noteResult(block["content"], call: call)
                default:
                    continue
                }
            }
        }
        return run
    }

    private mutating func noteResult(_ content: Any?, call: (tool: String, input: [String: Any])) {
        let text = content as? String ?? ""
        let payload = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
        if let path = payload["path"] as? String, !path.isEmpty {
            images.append(Image(tool: call.tool, path: path,
                                prompt: call.input["prompt"] as? String ?? "",
                                aspectRatio: call.input["aspect_ratio"] as? String,
                                references: call.input["image"] as? [String] ?? []))
        } else {
            let message = payload["message"] as? String ?? payload["error"] as? String ?? text
            failures.append("\(call.tool): \(message)")
        }
    }
}
