import Foundation
import OrchestratorShared

/// Downloads a YouTube video into a folder, named after its title, as an
/// MP3 of its audio (`Format.audio`, best quality) or as an MP4
/// (`Format.video`: H.264 when YouTube has it, so AVFoundation plays it),
/// with tags and the thumbnail as cover art embedded either way.
/// Runs on the `watch_video` toolchain (`VideoWatchRuntime`: its yt-dlp and
/// ffmpeg, provisioned once, never on the user's PATH).
///
/// yt-dlp's stdout goes to a file the caller's `report` hears from as it
/// grows: `orc-title`, `orc-progress` and, last, the finished file's path.
/// Its diagnostics go to a log under `<App Support>/audio-player/youtube/`,
/// kept only when the download fails.
public enum YouTubeDownload {
    public enum Format: String, CaseIterable, Sendable {
        case audio
        case video

        public var fileExtension: String { self == .audio ? "mp3" : "mp4" }
    }

    public enum Event: Equatable, Sendable {
        /// The toolchain is being installed (first use, about a minute).
        case installing
        case title(String)
        /// 0…1 of a stream's download (a video has two: picture, then
        /// sound); ffmpeg's conversion or merge follows the last 1.
        case progress(Double)
    }

    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    /// The video `text` links to (watch, youtu.be, shorts, live, embed,
    /// music.youtube.com), as a clean watch URL; nil for anything else,
    /// a playlist on its own included.
    public static func videoURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host?.lowercased() else { return nil }
        let path = components.path.split(separator: "/").map(String.init)
        var id: String?
        if host == "youtu.be" {
            id = path.first
        } else if ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtube-nocookie.com", "www.youtube-nocookie.com"].contains(host) {
            if path.first == "watch" {
                id = components.queryItems?.first { $0.name == "v" }?.value
            } else if path.count >= 2, ["shorts", "live", "embed", "v"].contains(path[0]) {
                id = path[1]
            }
        }
        guard let id, id.count == 11, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        return URL(string: "https://www.youtube.com/watch?v=\(id)")
    }

    static func arguments(url: URL, folder: String, format: Format) -> [String] {
        let media: [String]
        switch format {
        case .audio:
            media = ["--extract-audio", "--audio-format", "mp3", "--audio-quality", "0"]
        case .video:
            // AVFoundation plays H.264 / HEVC in MP4, not YouTube's VP9.
            media = ["--format", "bv*[vcodec^=avc1]+ba[ext=m4a]/b[ext=mp4]/bv*+ba/b", "--merge-output-format", "mp4"]
        }
        return media + [
            "--embed-metadata", "--embed-thumbnail", "--convert-thumbnails", "jpg",
            "--no-playlist", "--no-warnings", "--no-overwrites",
            "--newline", "--progress",
            "--progress-template", "download:orc-progress %(progress._percent_str)s",
            "--print", "before_dl:orc-title %(title)s",
            "--print", "after_move:filepath",
            "-o", (folder as NSString).appendingPathComponent("%(title)s.%(ext)s"),
            "--", url.absoluteString,
        ]
    }

    /// What one stdout line says; nil for the rest.
    static func event(in line: String) -> Event? {
        if line.hasPrefix("orc-title ") {
            return .title(String(line.dropFirst("orc-title ".count)))
        }
        if line.hasPrefix("orc-progress ") {
            let number = line.dropFirst("orc-progress ".count).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")
            return Double(number).map { .progress(min(max($0 / 100, 0), 1)) }
        }
        return nil
    }

    /// The finished file: the last stdout line that is an existing path.
    static func finishedFile(in output: String) -> String? {
        output.split(separator: "\n").reversed().map(String.init).first {
            $0.hasPrefix("/") && FileManager.default.fileExists(atPath: $0)
        }
    }

    /// yt-dlp's own reason, from the log's `ERROR:` lines.
    static func reason(inLog tail: String) -> String? {
        tail.split(separator: "\n").last { $0.hasPrefix("ERROR:") }
            .map { $0.dropFirst("ERROR:".count).trimmingCharacters(in: .whitespaces) }
    }

    /// Downloads `url` into `folder` as `format` and returns the file's
    /// path. `report` is called off the main actor.
    public static func download(_ url: URL, as format: Format, to folder: String, report: @escaping @Sendable (Event) -> Void) async throws -> String {
        let runtime = VideoWatchRuntime(root: (VideoWatcher.defaultRoot() as NSString).appendingPathComponent("runtime"))
        if !runtime.isProvisioned { report(.installing) }
        let tools: VideoWatchRuntime.Resolved
        do {
            tools = try await runtime.ensure()
        } catch {
            throw Failure(description: "Couldn't install yt-dlp and ffmpeg: \(error)")
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

        let work = (PlaylistFile.defaultURL().deletingLastPathComponent().path as NSString).appendingPathComponent("youtube")
        let name = UUID().uuidString
        let log = (work as NSString).appendingPathComponent("\(name).log")
        let stdout = (work as NSString).appendingPathComponent("\(name).out")
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)

        var outcome = try await run(tools, url: url, format: format, folder: folder, stdout: stdout, log: log, report: report)
        // YouTube breaks older yt-dlp releases: a failure gets one retry
        // when a newer one could be installed.
        if outcome.result.status != 0, !outcome.result.timedOut, await runtime.updateYtDlp() {
            outcome = try await run(tools, url: url, format: format, folder: folder, stdout: stdout, log: log, report: report)
        }
        let output = outcome.output

        if outcome.result.status == 0, !outcome.result.timedOut, let file = finishedFile(in: output) {
            try? FileManager.default.removeItem(atPath: log)
            return file
        }
        if outcome.result.timedOut { throw Failure(description: "The download took over 30 minutes and was stopped. Log: \(log)") }
        let why = reason(inLog: outcome.result.logTail) ?? "yt-dlp exited with \(outcome.result.status)"
        throw Failure(description: "\(why) (log: \(log))")
    }

    /// One yt-dlp run, its progress lines reported as they come.
    private static func run(_ tools: VideoWatchRuntime.Resolved, url: URL, format: Format, folder: String,
                            stdout: String, log: String,
                            report: @escaping @Sendable (Event) -> Void) async throws -> (result: LoggedProcess.Outcome, output: String) {
        try? FileManager.default.removeItem(atPath: stdout)
        let watcher = Task.detached(priority: .utility) {
            var seen = 0
            while !Task.isCancelled {
                if let text = try? String(contentsOfFile: stdout, encoding: .utf8) {
                    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
                    for line in lines.dropFirst(seen) { if let event = event(in: line) { report(event) } }
                    seen = max(seen, lines.count)
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        let outcome: LoggedProcess.Outcome
        do {
            outcome = try await LoggedProcess.run(
                tools.ytDlp, arguments(url: url, folder: folder, format: format),
                environment: VideoWatchRuntime.environment(extraPath: tools.binDirectories),
                log: log, stdout: stdout, timeout: 30 * 60)
        } catch {
            watcher.cancel()
            throw Failure(description: "\(error)")
        }
        watcher.cancel()
        let output = (try? String(contentsOfFile: stdout, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(atPath: stdout)
        return (outcome, output)
    }
}
