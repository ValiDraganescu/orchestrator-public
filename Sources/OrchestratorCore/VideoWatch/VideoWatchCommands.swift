import Foundation
import OrchestratorShared

/// Control-socket handlers for `watch_video`, `video_frames` and
/// `video_transcript`. `orc mcp` relays the MCP tools here and turns the frame
/// paths in each response into image content.
public enum VideoWatchCommands {
    public static let commands: Set<String> = ["watch_video", "video_frames", "video_transcript"]

    static let defaultBatch = 12
    static let maxBatch = 24

    public static func execute(_ cmd: String, args: [String: AnyCodable]?,
                               watcher: VideoWatcher = .shared) async throws -> AnyCodable {
        do {
            switch cmd {
            case "watch_video":
                let request = try VideoWatchRequest(args: args)
                let inline = min(maxBatch, max(0, args?["inline_frames"]?.int ?? defaultBatch))
                let (analysis, cached) = try await watcher.watch(request, refresh: args?["refresh"]?.bool ?? false)
                return AnyCodable(analysis.watchResult(cached: cached, inlineFrames: inline))

            case "video_frames":
                let analysis = try await lookup(args, watcher: watcher)
                let start = max(1, args?["start_index"]?.int ?? 1)
                let count = min(maxBatch, max(1, args?["count"]?.int ?? defaultBatch))
                let page = analysis.frames(start: start, count: count)
                var out: [String: Any] = [
                    "analysis_id": analysis.id,
                    "source": analysis.source,
                    "frame_count": analysis.frames.count,
                    "frames": page.map(analysis.frameDict),
                ]
                if page.isEmpty {
                    out["note"] = "start_index \(start) is past the end — this video has \(analysis.frames.count) keyframes."
                }
                if args?["grids"]?.bool == true { out["grids"] = analysis.grids }
                return AnyCodable(out)

            case "video_transcript":
                let analysis = try await lookup(args, watcher: watcher)
                let cap = min(200_000, max(1_000, args?["max_chars"]?.int ?? VideoWatchAnalysis.transcriptCharCap))
                var out: [String: Any] = ["analysis_id": analysis.id, "source": analysis.source]
                if let text = analysis.transcript(maxChars: cap), let path = analysis.transcriptPath {
                    out["transcript"] = text
                    out["transcript_path"] = path
                } else {
                    out["note"] = "No transcript: the video has no speech, or it was analysed with transcribe=false."
                }
                return AnyCodable(out)

            default:
                throw CommandError("unknown video command \(cmd)")
            }
        } catch let e as VideoWatchError {
            throw CommandError(e.message)
        } catch let e as LoggedProcess.LaunchError {
            throw CommandError(e.message)
        }
    }

    private static func lookup(_ args: [String: AnyCodable]?, watcher: VideoWatcher) async throws -> VideoWatchAnalysis {
        if let id = args?["analysis_id"]?.string, !id.isEmpty {
            return try await watcher.analysis(id: id)
        }
        if let source = args?["source"]?.string, !source.isEmpty {
            return try await watcher.latestAnalysis(source: source)
        }
        throw VideoWatchError.invalid("analysis_id (from watch_video) or source required")
    }
}
