import Foundation
import OrchestratorShared

/// A finished crv run, read back from its output folder. crv writes
/// `MANIFEST.txt` (the model-facing summary: timeline, frames placed inside
/// the speech span they belong to, the transcript inside an
/// untrusted-content boundary), `frames/` + `frames.json` (source-video
/// timestamp per kept frame), `transcript.txt`, and `grids/` with `--grid`.
public struct VideoWatchAnalysis: Equatable, Sendable {
    public struct Frame: Equatable, Sendable {
        public var index: Int
        public var path: String
        public var timestamp: String
        public var timestampSeconds: Double
        public var reason: String
    }

    /// The cache key; `get_video_frames` / `get_video_transcript` take it.
    public var id: String
    public var source: String
    public var directory: String
    public var manifest: String
    public var frames: [Frame]
    public var grids: [String]
    public var transcriptPath: String?

    /// Model-facing text caps. The manifest carries the whole transcript, so
    /// a long talk is cut here and the rest stays one `get_video_transcript`
    /// call away.
    public static let manifestCharCap = 24_000
    public static let transcriptCharCap = 20_000

    public static func load(id: String, source: String, directory: String) throws -> VideoWatchAnalysis {
        let fm = FileManager.default
        let dir = directory as NSString
        let manifestPath = dir.appendingPathComponent("MANIFEST.txt")
        guard let manifest = try? String(contentsOfFile: manifestPath, encoding: .utf8) else {
            throw VideoWatchError.failed("crv produced no MANIFEST.txt in \(directory)")
        }
        let framesDir = dir.appendingPathComponent("frames")
        var frames: [Frame] = []
        if let data = fm.contents(atPath: dir.appendingPathComponent("frames.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let rows = json["frames"] as? [[String: Any]] {
            for row in rows {
                guard let file = row["file"] as? String else { continue }
                let path = (framesDir as NSString).appendingPathComponent(file)
                guard fm.fileExists(atPath: path) else { continue }
                let seconds = (row["timestamp_sec"] as? Double) ?? Double(row["timestamp_sec"] as? Int ?? 0)
                frames.append(Frame(index: frames.count + 1, path: path,
                                    timestamp: row["timestamp"] as? String ?? "",
                                    timestampSeconds: seconds,
                                    reason: row["selection_reason"] as? String ?? ""))
            }
        }
        if frames.isEmpty {
            // No frames.json (older crv) — fall back to the files, in name order.
            let names = ((try? fm.contentsOfDirectory(atPath: framesDir)) ?? [])
                .filter { ["jpg", "jpeg", "png"].contains(($0 as NSString).pathExtension.lowercased()) }
                .sorted()
            frames = names.enumerated().map { i, name in
                Frame(index: i + 1, path: (framesDir as NSString).appendingPathComponent(name),
                      timestamp: "", timestampSeconds: 0, reason: "")
            }
        }
        let gridsDir = dir.appendingPathComponent("grids")
        let grids = ((try? fm.contentsOfDirectory(atPath: gridsDir)) ?? [])
            .filter { ($0 as NSString).pathExtension.lowercased() == "jpg" }
            .sorted()
            .map { (gridsDir as NSString).appendingPathComponent($0) }
        let transcript = dir.appendingPathComponent("transcript.txt")
        return VideoWatchAnalysis(id: id, source: source, directory: directory,
                                  manifest: manifest, frames: frames, grids: grids,
                                  transcriptPath: fm.fileExists(atPath: transcript) ? transcript : nil)
    }

    /// 1-based page of frames; an out-of-range start yields an empty page.
    public func frames(start: Int, count: Int) -> [Frame] {
        let lower = max(1, start) - 1
        guard lower < frames.count, count > 0 else { return [] }
        return Array(frames[lower..<min(frames.count, lower + count)])
    }

    public func transcript(maxChars: Int) -> String? {
        guard let transcriptPath,
              let text = try? String(contentsOfFile: transcriptPath, encoding: .utf8) else { return nil }
        return Self.capped(text, maxChars, hint: "read \(transcriptPath) for the rest")
    }

    static func capped(_ text: String, _ cap: Int, hint: String) -> String {
        guard text.count > cap else { return text }
        return String(text.prefix(cap)) + "\n…[truncated at \(cap) characters — \(hint)]"
    }

    // MARK: - Wire shape

    func frameDict(_ f: Frame) -> [String: Any] {
        ["index": f.index, "path": f.path, "timestamp": f.timestamp,
         "timestamp_sec": f.timestampSeconds, "reason": f.reason]
    }

    /// The `watch_video` response. `orc mcp` turns `inline_frames` (or
    /// `grids`) into image content; every other frame stays addressable by
    /// path (the manifest's timeline names each one with its timestamp) or
    /// through `get_video_frames`.
    public func watchResult(cached: Bool, inlineFrames: Int) -> [String: Any] {
        var out: [String: Any] = [
            "analysis_id": id,
            "source": source,
            "directory": directory,
            "cached": cached,
            "frame_count": frames.count,
            "manifest": Self.capped(manifest, Self.manifestCharCap,
                                    hint: "call get_video_transcript for the full transcript"),
            "frames_directory": (directory as NSString).appendingPathComponent("frames"),
            "inline_frames": frames(start: 1, count: inlineFrames).map(frameDict),
            "grids": grids,
        ]
        if let transcriptPath { out["transcript_path"] = transcriptPath }
        return out
    }
}
