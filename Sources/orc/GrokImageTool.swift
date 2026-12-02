import Foundation
import MCP
import OrchestratorShared

/// `grok_image` — image generation and editing by xAI Imagine through the
/// Grok CLI (see `OrchestratorCore/GrokImage/`). This file is the MCP
/// surface: relative paths resolved against the caller's cwd (the app runs
/// elsewhere), and the result as a summary plus every image inline so the
/// model can look at what it got.
enum GrokImageTool {
    static let name = "grok_image"

    static let tool = Tool(
        name: name,
        description: """
        Generate or edit images with Grok Imagine (xAI). Use it whenever a task needs a real picture — app icons, illustrations, banners, mockup art, photos, textures — or a change to an existing image.
        Write `prompt` as a full visual description: subject, composition, style/medium, colours, lighting, and anything to avoid (e.g. "no text"). Imagine renders text poorly; leave lettering to code. The prompt is sent word for word; set `enhance: true` to let Grok expand a short idea into a detailed prompt instead.
        `reference_images` (absolute or cwd-relative paths) switches to editing: restyle, change, combine, or keep a subject's likeness in a new scene. A single-image edit keeps the input's aspect ratio.
        `output_dir` is where the files land (e.g. the project's assets folder; created if missing, never overwrites — `name` sets the file stem). Without it they stay only in Orchestrator's run folder, which is pruned. Each image takes ~20–40 s; output is JPEG (1024×1024 for 1:1, 1280×720 for 16:9).
        The images are returned inline: look at them and say so if one misses the brief, then call again with a sharper prompt.
        """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "prompt": .object(["type": .string("string"),
                                   "description": .string("What the image should show, described visually.")]),
                "aspect_ratio": .object(["type": .string("string"),
                                         "enum": .array(["auto", "1:1", "16:9", "9:16", "4:3", "3:4", "3:2", "2:3",
                                                         "2:1", "1:2", "19.5:9", "9:19.5", "20:9", "9:20"].map { .string($0) }),
                                         "description": .string("1:1 icons/avatars, 16:9 banners/landscapes, 9:16 phone wallpapers/stories, 3:2 / 2:3 photos and posters. Default auto.")]),
                "count": .object(["type": .string("integer"), "minimum": .int(1), "maximum": .int(4),
                                  "description": .string("How many variations (default 1).")]),
                "reference_images": .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                             "description": .string("Existing images to edit or draw the subject/style from (up to 8).")]),
                "output_dir": .object(["type": .string("string"),
                                       "description": .string("Folder to save the images in (absolute or relative to your cwd).")]),
                "name": .object(["type": .string("string"),
                                 "description": .string("File stem, e.g. `app-icon` → app-icon.jpg, app-icon-2.jpg (default grok-image).")]),
                "enhance": .object(["type": .string("boolean"),
                                    "description": .string("Let Grok rewrite the prompt into a detailed one (default false: sent verbatim).")]),
                "model": .object(["type": .string("string"),
                                  "description": .string("Grok model id driving the tools. Only when the user asked for one.")]),
            ]),
            "required": .array([.string("prompt")]),
        ]))

    static func content(_ r: [String: Any]) -> [Tool.Content] {
        let images = r["images"] as? [[String: Any]] ?? []
        var stats = ["\(images.count) of \(r["requested"] as? Int ?? images.count) image\(images.count == 1 ? "" : "s")"]
        if let seconds = (r["duration_seconds"] as? NSNumber)?.doubleValue { stats.append("\(Int(seconds.rounded())) s") }
        if let cost = (r["cost_usd"] as? NSNumber)?.doubleValue { stats.append(String(format: "$%.3f Grok tokens", cost)) }

        var out: [Tool.Content] = [VideoWatchTools.text("Grok Imagine (\(stats.joined(separator: " · ")))")]
        for (i, image) in images.enumerated() {
            let path = image["path"] as? String ?? ""
            var label = "image \(i + 1)/\(images.count) — \(path)"
            if let w = image["width"] as? Int, let h = image["height"] as? Int { label += " (\(w)×\(h))" }
            label += " · \(image["tool"] as? String ?? "image_gen")"
            if r["enhanced"] as? Bool == true, let prompt = image["prompt"] as? String {
                label += "\nprompt Grok used: \(prompt)"
            }
            out.append(VideoWatchTools.text(label))
            out.append(VideoWatchTools.image(at: path))
        }
        var tail: [String] = []
        let failures = r["failures"] as? [String] ?? []
        if !failures.isEmpty {
            tail.append("Failed calls (Grok retries capacity errors itself):")
            tail += failures.map { "- \($0)" }
        }
        if let dir = r["run_dir"] as? String { tail.append("Run folder: \(dir)") }
        if !tail.isEmpty { out.append(VideoWatchTools.text(tail.joined(separator: "\n"))) }
        return out
    }
}

extension MCPServer {
    func grokImageTool(args: [String: MCP.Value]) async -> CallTool.Result {
        guard let prompt = args["prompt"]?.stringValue,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return errorResult("prompt required")
        }
        var cmdArgs: [String: AnyCodable] = ["prompt": AnyCodable(prompt)]
        for key in ["aspect_ratio", "name", "model"] {
            if let v = args[key]?.stringValue, !v.isEmpty { cmdArgs[key] = AnyCodable(v) }
        }
        if let dir = args["output_dir"]?.stringValue, !dir.isEmpty {
            cmdArgs["output_dir"] = AnyCodable(VideoWatchTools.resolveSource(dir))
        }
        if let refs = args["reference_images"]?.arrayValue {
            cmdArgs["reference_images"] = AnyCodable(refs.compactMap(\.stringValue).map(VideoWatchTools.resolveSource))
        } else if let one = args["reference_images"]?.stringValue, !one.isEmpty {
            cmdArgs["reference_images"] = AnyCodable([VideoWatchTools.resolveSource(one)])
        }
        if let count = args["count"].flatMap({ $0.intValue ?? $0.doubleValue.map { Int($0) } }) {
            cmdArgs["count"] = AnyCodable(count)
        }
        if let enhance = args["enhance"]?.boolValue { cmdArgs["enhance"] = AnyCodable(enhance) }

        let response = await request(OrchestratorShared.Request(cmd: "grok_image", args: cmdArgs))
        guard response.ok else { return errorResult(response.error ?? "unknown error") }
        guard let result = response.result?.value as? [String: Any] else {
            return errorResult("grok_image: empty response")
        }
        return .init(content: GrokImageTool.content(result), isError: false)
    }
}
