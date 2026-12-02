import Foundation
import MCP
import OrchestratorShared

/// `grok_video` — video generation by xAI Imagine through the Grok CLI (see
/// `OrchestratorCore/GrokVideo/`). This file is the MCP surface: relative
/// paths resolved against the caller's cwd, and the result as a summary plus
/// a few stills of every video inline so the model can see what it got.
enum GrokVideoTool {
    static let name = "grok_video"

    static let tool = Tool(
        name: name,
        description: """
        Generate short videos (MP4, 1–15 s) with Grok Imagine (xAI). Three ways in:
        - `prompt` only: Grok first renders an opening still with Grok Imagine, then animates it. Describe the scene, subject, style AND the motion/camera move.
        - `prompt` + `image`: animates that image (it is the first frame; the video keeps its aspect ratio). The prompt describes the motion ("slow push-in, hair moving in the wind").
        - `reference_images` (up to 14 people/objects/settings to keep consistent, re-rendered not pasted), `last_frame` (exact closing frame; same file as `image` = seamless loop) and/or `voices` (up to 3 preset voice ids, e.g. ara, eve, leo, rex, for speaking subjects) switch to reference mode; `image` is then the exact first frame. Tag references in the prompt as <IMAGE_0>, <IMAGE_1>… in the order `image`, `reference_images`, `last_frame` (so with `image` set the first reference is <IMAGE_1>), and voices as <AUDIO_0>….
        `duration`: 6 (default) or 10 s; 1–15 in reference mode. `resolution`: 480p (default) or 720p. `aspect_ratio` applies to the generated opening still or to reference mode, never to an animated `image`.
        The prompt is sent word for word; `enhance: true` lets Grok write the prompts. `output_dir` is where the files land (created if missing, never overwrites; `name` sets the stem). Without it they stay only in Orchestrator's pruned run folder.
        Each video takes about 30 s–2 min. Three stills per video (start, middle, end) come back inline: check them, and use watch_video on the file if you need the motion itself.
        """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "prompt": .object(["type": .string("string"),
                                   "description": .string("What happens in the video: scene, subject, motion, camera.")]),
                "image": .object(["type": .string("string"),
                                  "description": .string("Image to animate / exact first frame (absolute or relative to your cwd).")]),
                "last_frame": .object(["type": .string("string"),
                                       "description": .string("Exact closing frame. The same file as `image` makes a seamless loop.")]),
                "reference_images": .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                             "description": .string("Up to 14 references (characters, products, settings) the video keeps consistent.")]),
                "voices": .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                   "description": .string("Up to 3 preset voice ids the subjects speak in (ara, eve, leo, rex, …).")]),
                "duration": .object(["type": .string("integer"), "minimum": .int(1), "maximum": .int(15),
                                     "description": .string("Seconds: 6 or 10 (default 6); 1–15 with reference_images, last_frame or voices.")]),
                "resolution": .object(["type": .string("string"), "enum": .array([.string("480p"), .string("720p")]),
                                       "description": .string("Default 480p.")]),
                "aspect_ratio": .object(["type": .string("string"),
                                         "enum": .array(["1:1", "16:9", "9:16", "4:3", "3:4", "3:2", "2:3"].map { .string($0) }),
                                         "description": .string("16:9 landscape, 9:16 stories/reels, 1:1 square. Not with an `image` to animate.")]),
                "count": .object(["type": .string("integer"), "minimum": .int(1), "maximum": .int(4),
                                  "description": .string("How many variations (default 1).")]),
                "output_dir": .object(["type": .string("string"),
                                       "description": .string("Folder to save the videos in (absolute or relative to your cwd).")]),
                "name": .object(["type": .string("string"),
                                 "description": .string("File stem, e.g. `intro` → intro.mp4, intro-2.mp4 (default grok-video).")]),
                "enhance": .object(["type": .string("boolean"),
                                    "description": .string("Let Grok write the prompts (default false: sent verbatim).")]),
                "model": .object(["type": .string("string"),
                                  "description": .string("Grok model id driving the tools. Only when the user asked for one.")]),
            ]),
            "required": .array([.string("prompt")]),
        ]))

    static func content(_ r: [String: Any]) -> [Tool.Content] {
        let videos = r["videos"] as? [[String: Any]] ?? []
        var stats = ["\(videos.count) of \(r["requested"] as? Int ?? videos.count) video\(videos.count == 1 ? "" : "s")"]
        if let seconds = (r["duration_seconds"] as? NSNumber)?.doubleValue { stats.append("\(Int(seconds.rounded())) s") }
        if let cost = (r["cost_usd"] as? NSNumber)?.doubleValue { stats.append(String(format: "$%.3f Grok tokens", cost)) }

        var out: [Tool.Content] = [VideoWatchTools.text("Grok Imagine video (\(stats.joined(separator: " · ")))")]
        for (i, video) in videos.enumerated() {
            var label = "video \(i + 1)/\(videos.count) — \(video["path"] as? String ?? "")"
            var facts: [String] = []
            if let w = video["width"] as? Int, let h = video["height"] as? Int { facts.append("\(w)×\(h)") }
            if let s = (video["seconds"] as? NSNumber)?.doubleValue { facts.append(String(format: "%.1f s", s)) }
            facts.append(video["tool"] as? String ?? "image_to_video")
            label += " (\(facts.joined(separator: " · ")))"
            if let still = video["first_frame"] as? String { label += "\nopening still: \(still)" }
            if r["enhanced"] as? Bool == true {
                if let p = video["first_frame_prompt"] as? String { label += "\nstill prompt Grok used: \(p)" }
                if let p = video["prompt"] as? String { label += "\nvideo prompt Grok used: \(p)" }
            }
            let frames = video["frames"] as? [String] ?? []
            if !frames.isEmpty { label += "\nstills (start · middle · end):" }
            out.append(VideoWatchTools.text(label))
            out += frames.map(VideoWatchTools.image(at:))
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
    func grokVideoTool(args: [String: MCP.Value]) async -> CallTool.Result {
        guard let prompt = args["prompt"]?.stringValue,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return errorResult("prompt required")
        }
        var cmdArgs: [String: AnyCodable] = ["prompt": AnyCodable(prompt)]
        for key in ["aspect_ratio", "resolution", "name", "model"] {
            if let v = args[key]?.stringValue, !v.isEmpty { cmdArgs[key] = AnyCodable(v) }
        }
        for key in ["output_dir", "image", "last_frame"] {
            if let v = args[key]?.stringValue, !v.isEmpty { cmdArgs[key] = AnyCodable(VideoWatchTools.resolveSource(v)) }
        }
        if let refs = args["reference_images"]?.arrayValue {
            cmdArgs["reference_images"] = AnyCodable(refs.compactMap(\.stringValue).map(VideoWatchTools.resolveSource))
        } else if let one = args["reference_images"]?.stringValue, !one.isEmpty {
            cmdArgs["reference_images"] = AnyCodable([VideoWatchTools.resolveSource(one)])
        }
        if let voices = args["voices"]?.arrayValue {
            cmdArgs["voices"] = AnyCodable(voices.compactMap(\.stringValue))
        } else if let one = args["voices"]?.stringValue, !one.isEmpty {
            cmdArgs["voices"] = AnyCodable([one])
        }
        for key in ["count", "duration"] {
            if let n = args[key].flatMap({ $0.intValue ?? $0.doubleValue.map { Int($0.rounded()) } }) {
                cmdArgs[key] = AnyCodable(n)
            }
        }
        if let enhance = args["enhance"]?.boolValue { cmdArgs["enhance"] = AnyCodable(enhance) }

        let response = await request(OrchestratorShared.Request(cmd: "grok_video", args: cmdArgs))
        guard response.ok else { return errorResult(response.error ?? "unknown error") }
        guard let result = response.result?.value as? [String: Any] else {
            return errorResult("grok_video: empty response")
        }
        return .init(content: GrokVideoTool.content(result), isError: false)
    }
}
