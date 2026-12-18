import Foundation

/// Gets the video onto disk as `<work>/media/source.<ext>` before crv runs,
/// together with any subtitle track worth trusting as `media/source.srt`
/// (crv reads a sidecar next to a local file as the video's own subtitles).
///
/// - URL: `yt-dlp -J` once for metadata (title, language, caption tracks),
///   then one download that also fetches the best **manual** caption track:
///   the requested language, else the video's own, else English (crv's
///   `remote_subtitle_lang` preference, never `--sub-langs all`, which
///   YouTube answers with 150+ auto-translations). Auto-captions are NOT
///   fetched up front — Parakeet beats them (punctuation, casing) — only as
///   a fallback for languages Parakeet lacks (`fetchAutoCaptions`).
/// - Local file: symlinked in (never copied, never written next to), plus a
///   copy of the user's own `<name>.srt` / `.vtt` sidecar when present.
struct VideoWatchMedia {
    var video: String
    var title: String?
    /// The video's spoken language per the platform, when it says.
    var language: String?
    /// How the sidecar at `media/source.srt|vtt` got there, when there is one.
    var subtitleOrigin: String?
    var hasEmbeddedSubtitles = false
    var hasAudio = true
    /// Auto-caption tracks the platform offers (URL sources only).
    var autoCaptionLanguages: [String] = []

    static let subtitleExtensions: Set<String> = ["srt", "vtt", "ass", "ssa", "lrc", "ttml", "srv1", "srv2", "srv3", "json3"]

    static func mediaDir(_ work: String) -> String { (work as NSString).appendingPathComponent("media") }

    static func sidecar(in work: String) -> String? {
        let dir = mediaDir(work)
        return ["srt", "vtt"].map { (dir as NSString).appendingPathComponent("source.\($0)") }
            .first { FileManager.default.fileExists(atPath: $0) }
    }

    static func prepare(_ request: VideoWatchRequest, runtime: VideoWatchRuntime.Resolved,
                        work: String, log: String) async throws -> VideoWatchMedia {
        let fm = FileManager.default
        let dir = mediaDir(work)
        try? fm.removeItem(atPath: dir)
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)

        var media: VideoWatchMedia
        switch request.source {
        case .file(let path):
            let ext = (path as NSString).pathExtension.isEmpty ? "mp4" : (path as NSString).pathExtension
            let link = (dir as NSString).appendingPathComponent("source.\(ext)")
            try fm.createSymbolicLink(atPath: link, withDestinationPath: path)
            media = VideoWatchMedia(video: link)
            let stem = (path as NSString).deletingPathExtension
            for sub in ["srt", "vtt"] where fm.fileExists(atPath: "\(stem).\(sub)") {
                try fm.copyItem(atPath: "\(stem).\(sub)", toPath: (dir as NSString).appendingPathComponent("source.\(sub)"))
                media.subtitleOrigin = "the file's own subtitles (\((stem as NSString).lastPathComponent).\(sub))"
                break
            }

        case .url(let url):
            let info = try await metadata(url, request: request, runtime: runtime, work: work, log: log)
            let manual = (info["subtitles"] as? [String: Any]) ?? [:]
            let auto = (info["automatic_captions"] as? [String: Any]) ?? [:]
            let spoken = (info["language"] as? String)?.lowercased()
            let track = pickTrack(Array(manual.keys), wanted: [request.language, spoken, "en"])

            var args = ytDlpBase(url, request: request, dir: dir)
            if let track { args += ["--write-subs", "--sub-langs", track, "--convert-subs", "srt"] }
            var outcome = try await LoggedProcess.run(runtime.ytDlp, args, environment: env(runtime),
                                                          log: log, append: true, timeout: 60 * 60)
            if outcome.status != 0 || findVideo(in: dir) == nil, track != nil {
                // A caption fetch can fail on its own (429s); the video matters more.
                outcome = try await LoggedProcess.run(runtime.ytDlp, ytDlpBase(url, request: request, dir: dir),
                                                          environment: env(runtime), log: log, append: true, timeout: 60 * 60)
            }
            guard let video = findVideo(in: dir) else {
                throw VideoWatchError.failed("download failed (yt-dlp exit \(outcome.status)). Log: \(log)\n\(outcome.logTail)")
            }
            media = VideoWatchMedia(video: video, title: info["title"] as? String, language: spoken)
            media.autoCaptionLanguages = Array(auto.keys)
            if let track, adoptDownloadedSubtitle(in: dir) {
                media.subtitleOrigin = "the platform's own captions (\(track))"
            }
        }

        let streams = try await probeStreams(media.video, runtime: runtime, work: work, log: log)
        media.hasAudio = streams.contains("audio")
        media.hasEmbeddedSubtitles = streams.contains("subtitle")
        return media
    }

    /// Fallback for a language Parakeet has no model for: the platform's
    /// auto-generated captions. Returns the track used, or nil.
    static func fetchAutoCaptions(_ request: VideoWatchRequest, media: VideoWatchMedia,
                                  runtime: VideoWatchRuntime.Resolved, work: String, log: String) async throws -> String? {
        guard case .url(let url) = request.source,
              let track = pickTrack(media.autoCaptionLanguages, wanted: [request.language, media.language, "en"]) else {
            return nil
        }
        let dir = mediaDir(work)
        var args = ["--no-playlist", "--no-warnings", "--skip-download", "--write-auto-subs",
                    "--sub-langs", track, "--convert-subs", "srt",
                    "-o", (dir as NSString).appendingPathComponent("source.%(ext)s")]
        if let browser = request.cookiesFromBrowser { args += ["--cookies-from-browser", browser] }
        args += ["--", url]
        _ = try await LoggedProcess.run(runtime.ytDlp, args, environment: env(runtime),
                                            log: log, append: true, timeout: 10 * 60)
        return adoptDownloadedSubtitle(in: dir) ? track : nil
    }

    // MARK: - Pieces

    private static func env(_ runtime: VideoWatchRuntime.Resolved) -> [String: String] {
        VideoWatchRuntime.environment(extraPath: runtime.binDirectories)
    }

    private static func ytDlpBase(_ url: String, request: VideoWatchRequest, dir: String) -> [String] {
        var a = ["--no-playlist", "--no-warnings", "--no-progress",
                 "-o", (dir as NSString).appendingPathComponent("source.%(ext)s"),
                 "--merge-output-format", "mp4"]
        if let browser = request.cookiesFromBrowser { a += ["--cookies-from-browser", browser] }
        return a + ["--", url]
    }

    private static func metadata(_ url: String, request: VideoWatchRequest, runtime: VideoWatchRuntime.Resolved,
                                 work: String, log: String) async throws -> [String: Any] {
        let out = (work as NSString).appendingPathComponent("info.json")
        defer { try? FileManager.default.removeItem(atPath: out) }
        var args = ["-J", "--no-playlist", "--no-warnings"]
        if let browser = request.cookiesFromBrowser { args += ["--cookies-from-browser", browser] }
        args += ["--", url]
        var outcome = try await LoggedProcess.run(runtime.ytDlp, args, environment: env(runtime),
                                                      log: log, append: true, stdout: out, timeout: 5 * 60)
        // The first call to the site: when it fails, a newer yt-dlp gets one try.
        if outcome.status != 0, !outcome.timedOut, !runtime.root.isEmpty,
           await VideoWatchRuntime(root: runtime.root).updateYtDlp() {
            outcome = try await LoggedProcess.run(runtime.ytDlp, args, environment: env(runtime),
                                                  log: log, append: true, stdout: out, timeout: 5 * 60)
        }
        guard outcome.status == 0,
              let data = FileManager.default.contents(atPath: out),
              let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw VideoWatchError.failed("yt-dlp could not read \(url) (exit \(outcome.status)). Log: \(log)\n\(outcome.logTail)")
        }
        return info
    }

    /// One exact track code: the first wanted language with a track, matched
    /// exactly or by base code (`en` finds `en-US`). Never a live-chat track.
    static func pickTrack(_ tracks: [String], wanted: [String?]) -> String? {
        let usable = tracks.filter { $0 != "live_chat" }.sorted()
        for want in wanted.compactMap({ $0 }) where want != "auto" && !want.isEmpty {
            if usable.contains(want) { return want }
            if let hit = usable.first(where: { $0.split(separator: "-").first.map(String.init) == want }) { return hit }
        }
        return nil
    }

    /// `source.<lang>.srt` → `source.srt`, the name crv looks for.
    @discardableResult
    static func adoptDownloadedSubtitle(in dir: String) -> Bool {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted()
        for ext in ["srt", "vtt"] {
            guard let hit = names.first(where: { $0.hasPrefix("source.") && $0.hasSuffix(".\(ext)") && $0 != "source.\(ext)" }) else { continue }
            let target = (dir as NSString).appendingPathComponent("source.\(ext)")
            try? fm.removeItem(atPath: target)
            if (try? fm.moveItem(atPath: (dir as NSString).appendingPathComponent(hit), toPath: target)) != nil { return true }
        }
        return false
    }

    static func findVideo(in dir: String) -> String? {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
        let hit = names.first { name in
            let ext = (name as NSString).pathExtension.lowercased()
            return name.hasPrefix("source.") && !subtitleExtensions.contains(ext)
                && !["part", "ytdl", "tmp", "json"].contains(ext) && !name.contains(".part")
        }
        return hit.map { (dir as NSString).appendingPathComponent($0) }
    }

    /// Stream kinds in the file (`video`, `audio`, `subtitle`).
    private static func probeStreams(_ video: String, runtime: VideoWatchRuntime.Resolved,
                                     work: String, log: String) async throws -> Set<String> {
        let out = (work as NSString).appendingPathComponent("streams.txt")
        defer { try? FileManager.default.removeItem(atPath: out) }
        let outcome = try await LoggedProcess.run(
            runtime.ffprobe, ["-v", "error", "-show_entries", "stream=codec_type", "-of", "csv=p=0", video],
            environment: env(runtime), log: log, append: true, stdout: out, timeout: 120)
        guard outcome.status == 0, let text = try? String(contentsOfFile: out, encoding: .utf8) else {
            throw VideoWatchError.failed("ffprobe could not read the video:\n\(outcome.logTail)")
        }
        return Set(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) })
    }
}
