import Foundation
import OrchestratorShared

/// Runs `watch_video` jobs: provisions the runtime once, runs crv into a
/// per-request cache folder, and serves finished analyses back by id.
///
/// Layout under `<App Support>/<namespace>/video-watch/`:
///
///     runtime/                  VideoWatchRuntime (venv, ffmpeg out-link)
///     analyses/<key>/request.json  source + options, for lookups by source
///     analyses/<key>/crv.log       the crv run's output
///     analyses/<key>/done          present once the analysis is complete
///     analyses/<key>/out/          crv's output folder (MANIFEST.txt, frames/…)
///
/// An actor, never the main actor: provisioning and crv runs take minutes.
/// Two calls for the same key share one run.
public actor VideoWatcher {
    public static let shared = VideoWatcher(root: defaultRoot())

    /// Newest analyses kept; older ones are deleted after each new run.
    public static let retainedAnalyses = 60
    public static let runTimeout: TimeInterval = 60 * 60

    public nonisolated let root: String
    public nonisolated let runtime: VideoWatchRuntime
    private var provisioning: Task<VideoWatchRuntime.Resolved, Error>?
    private var inFlight: [String: Task<VideoWatchAnalysis, Error>] = [:]

    /// `runtimeRoot` defaults to `<root>/runtime`; tests share one real
    /// toolchain across throwaway analysis roots.
    public init(root: String, runtimeRoot: String? = nil) {
        self.root = root
        self.runtime = VideoWatchRuntime(root: runtimeRoot ?? (root as NSString).appendingPathComponent("runtime"))
    }

    public static func defaultRoot() -> String {
        let fm = FileManager.default
        let base = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                appropriateFor: nil, create: true)) ?? fm.homeDirectoryForCurrentUser
        return base
            .appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("video-watch", isDirectory: true)
            .path
    }

    var analysesRoot: String { (root as NSString).appendingPathComponent("analyses") }

    func folder(_ key: String) -> String { (analysesRoot as NSString).appendingPathComponent(key) }

    // MARK: - Watch

    /// Returns the cached analysis when one exists (unless `refresh`), else
    /// runs crv. `cached` tells the caller which.
    public func watch(_ request: VideoWatchRequest, refresh: Bool = false) async throws -> (VideoWatchAnalysis, cached: Bool) {
        let key = request.cacheKey
        if let running = inFlight[key] {
            return (try await running.value, false)
        }
        if !refresh, let done = try? completedAnalysis(key) {
            return (done, true)
        }
        let task = Task { try await self.run(request, key: key) }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return (try await task.value, false)
    }

    private func run(_ request: VideoWatchRequest, key: String) async throws -> VideoWatchAnalysis {
        let resolved = try await provision()
        let fm = FileManager.default
        let dir = folder(key)
        let out = (dir as NSString).appendingPathComponent("out")
        try? fm.removeItem(atPath: (dir as NSString).appendingPathComponent("done"))
        try? fm.removeItem(atPath: out)
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let meta: [String: Any] = ["source": request.source.display,
                                   "language": request.language,
                                   "crv_version": VideoWatchRuntime.crvVersion]
        try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent("request.json")))
        defer { try? fm.removeItem(atPath: VideoWatchMedia.mediaDir(dir)) }

        Log.info("video-watch: analysing \(request.source.display) → \(key)")
        let log = (dir as NSString).appendingPathComponent("crv.log")
        let media = try await VideoWatchMedia.prepare(request, runtime: resolved, work: dir, log: log)
        let (crvTranscribes, transcriptNote) = await transcript(for: request, media: media,
                                                                runtime: resolved, work: dir, log: log)

        let outcome = try await LoggedProcess.run(
            resolved.crv, request.crvArguments(outputDirectory: out, input: media.video, transcribe: crvTranscribes),
            environment: VideoWatchRuntime.environment(extraPath: resolved.binDirectories),
            cwd: dir, log: log, append: true, timeout: Self.runTimeout)
        guard outcome.status == 0, !outcome.timedOut else {
            try? fm.removeItem(atPath: out)
            let why = outcome.timedOut ? "timed out after \(Int(Self.runTimeout / 60)) min" : "exit \(outcome.status)"
            Log.info("video-watch: crv failed for \(key) (\(why))")
            throw VideoWatchError.failed("crv failed (\(why)). Log: \(log)\n\(outcome.logTail)")
        }
        // crv keeps a copy of the whole video (`source.<ext>`); the analysis
        // never needs it again and it dwarfs the frames.
        for name in (try? fm.contentsOfDirectory(atPath: out)) ?? [] where name.hasPrefix("source.") {
            try? fm.removeItem(atPath: (out as NSString).appendingPathComponent(name))
        }
        let manifestPath = (out as NSString).appendingPathComponent("MANIFEST.txt")
        if let manifest = try? String(contentsOfFile: manifestPath, encoding: .utf8) {
            try? Self.patchManifest(manifest, source: request.source.display, title: media.title,
                                    transcriptNote: transcriptNote)
                .write(toFile: manifestPath, atomically: true, encoding: .utf8)
        }
        let analysis = try VideoWatchAnalysis.load(id: key, source: request.source.display, directory: out)
        fm.createFile(atPath: (dir as NSString).appendingPathComponent("done"), contents: Data())
        Log.info("video-watch: \(key) done — \(analysis.frames.count) frames")
        prune()
        return analysis
    }

    /// Decides where the transcript comes from, producing the sidecar when it
    /// is ours. Returns whether crv should read subtitles at all (false means
    /// `--no-transcribe`: there are none, and crv must not go looking for a
    /// Whisper it doesn't have) and the manifest's transcript note.
    private func transcript(for request: VideoWatchRequest, media: VideoWatchMedia,
                            runtime: VideoWatchRuntime.Resolved, work: String,
                            log: String) async -> (Bool, String?) {
        guard request.transcribe else { return (false, nil) }
        if let origin = media.subtitleOrigin { return (true, "from \(origin)") }
        if media.hasEmbeddedSubtitles { return (true, nil) }  // crv reads the track itself
        guard media.hasAudio else { return (false, "(none — no subtitles and no audio track)") }

        let spoken = request.language != "auto"
            ? request.language
            : media.language.flatMap { $0.split(separator: "-").first.map(String.init) } ?? "auto"
        if let version = VideoWatchTranscriber.model(for: spoken) {
            let srt = (VideoWatchMedia.mediaDir(work) as NSString).appendingPathComponent("source.srt")
            do {
                let cues = try await VideoWatchTranscriber.transcribe(
                    video: media.video, ffmpeg: runtime.ffmpeg,
                    from: request.from.map(VideoWatchRequest.seconds), to: request.to.map(VideoWatchRequest.seconds),
                    version: version, language: spoken, srt: srt, workDir: work, log: log)
                if cues > 0 {
                    return (true, "transcribed locally by \(VideoWatchTranscriber.modelName(version))")
                }
                return (false, "(none — \(VideoWatchTranscriber.modelName(version)) heard no speech)")
            } catch {
                Log.info("video-watch: local transcription failed: \(error)")
                return (false, "(none — local transcription failed: \((error as? VideoWatchError)?.message ?? "\(error)"))")
            }
        }
        if let track = try? await VideoWatchMedia.fetchAutoCaptions(request, media: media, runtime: runtime,
                                                                    work: work, log: log) {
            return (true, "from the platform's auto-generated captions (\(track)) — no local speech model for `\(spoken)`")
        }
        return (false, "(none — no subtitles, and no local speech model for `\(spoken)`)")
    }

    /// crv saw a local file: put the real source (and title) back in the
    /// manifest header and say where the transcript came from.
    static func patchManifest(_ manifest: String, source: String, title: String?, transcriptNote: String?) -> String {
        var lines = manifest.components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { $0.hasPrefix("source: ") }) {
            lines[i] = "source: \(source)"
            if let title, !title.isEmpty { lines.insert("title: \(title)", at: i + 1) }
        }
        if let note = transcriptNote, let i = lines.firstIndex(where: { $0.hasPrefix("transcript: ") }) {
            let line = lines[i]
            if let open = line.range(of: " (from the video's own subtitles)") {
                lines[i] = line.replacingCharacters(in: open, with: " (\(note))")
            } else if line.contains("(skipped: --no-transcribe)") {
                lines[i] = "transcript: \(note)"
            }
        }
        return lines.joined(separator: "\n")
    }

    private func provision() async throws -> VideoWatchRuntime.Resolved {
        if let provisioning { return try await provisioning.value }
        let runtime = self.runtime
        let task = Task { try await runtime.ensure() }
        provisioning = task
        do {
            return try await task.value
        } catch {
            provisioning = nil  // let the next call retry
            throw error
        }
    }

    // MARK: - Lookup

    /// A finished analysis by its id (the cache key `watch_video` returned).
    public func analysis(id: String) throws -> VideoWatchAnalysis {
        guard id.range(of: "^[0-9a-f]{16}$", options: .regularExpression) != nil else {
            throw VideoWatchError.invalid("analysis_id must be the 16-hex id watch_video returned")
        }
        guard let found = try? completedAnalysis(id) else {
            throw VideoWatchError.invalid("no finished analysis \(id) — call watch_video first")
        }
        return found
    }

    /// The newest finished analysis of `source`, whatever its options.
    public func latestAnalysis(source: String) throws -> VideoWatchAnalysis {
        let fm = FileManager.default
        var best: (Date, String)?
        for key in (try? fm.contentsOfDirectory(atPath: analysesRoot)) ?? [] {
            let dir = folder(key)
            guard let data = fm.contents(atPath: (dir as NSString).appendingPathComponent("request.json")),
                  let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  meta["source"] as? String == source,
                  let attrs = try? fm.attributesOfItem(atPath: (dir as NSString).appendingPathComponent("done")),
                  let date = attrs[.modificationDate] as? Date else { continue }
            if best == nil || date > best!.0 { best = (date, key) }
        }
        guard let key = best?.1, let found = try? completedAnalysis(key) else {
            throw VideoWatchError.invalid("no finished analysis of \(source) — call watch_video first")
        }
        return found
    }

    private func completedAnalysis(_ key: String) throws -> VideoWatchAnalysis {
        let dir = folder(key)
        guard FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent("done")),
              let data = FileManager.default.contents(atPath: (dir as NSString).appendingPathComponent("request.json")),
              let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let source = meta["source"] as? String else {
            throw VideoWatchError.invalid("no finished analysis \(key)")
        }
        return try VideoWatchAnalysis.load(id: key, source: source,
                                           directory: (dir as NSString).appendingPathComponent("out"))
    }

    /// Keeps the newest `retainedAnalyses` finished analyses. Unfinished
    /// folders are left alone — one may be running.
    private func prune() {
        let fm = FileManager.default
        let finished: [(Date, String)] = ((try? fm.contentsOfDirectory(atPath: analysesRoot)) ?? []).compactMap { key in
            guard inFlight[key] == nil,
                  let attrs = try? fm.attributesOfItem(atPath: (folder(key) as NSString).appendingPathComponent("done")),
                  let date = attrs[.modificationDate] as? Date else { return nil }
            return (date, key)
        }
        for (_, key) in finished.sorted(by: { $0.0 > $1.0 }).dropFirst(Self.retainedAnalyses) {
            try? fm.removeItem(atPath: folder(key))
        }
    }
}
