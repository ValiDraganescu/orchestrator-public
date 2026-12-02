import FluidAudio
import Foundation
import XCTest
import OrchestratorShared
@testable import OrchestratorCore

/// `watch_video` / `video_frames` / `video_transcript` (VideoWatch/).
///
/// The unit tests cover validation, the crv argv, the cache key and reading a
/// finished analysis back. `testLivePipeline` runs the real thing — provisions
/// ffmpeg (nix) + crv (uv), renders a clip with `say` speech, transcribes it
/// with Parakeet and analyses it; `testLiveURL` does the same for a YouTube
/// URL with captions. Both only run with `VIDEO_WATCH_LIVE=1`.
final class VideoWatchTests: XCTestCase {
    private var tmp: String!

    override func setUp() async throws {
        try await super.setUp()
        TestNamespaceIsolation.activate()
        tmp = (NSTemporaryDirectory() as NSString).appendingPathComponent("orc-video-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tmp { try? FileManager.default.removeItem(atPath: tmp) }
        try await super.tearDown()
    }

    private func touch(_ path: String, _ contents: String = "x") throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try contents.write(toFile: path, atomically: true, encoding: .utf8)
    }

    // MARK: - Request

    func testURLSourceAndDefaultArguments() throws {
        let r = try VideoWatchRequest(args: ["source": AnyCodable("https://youtu.be/abc")])
        XCTAssertEqual(r.source, .url("https://youtu.be/abc"))
        XCTAssertEqual(r.language, "auto")
        XCTAssertEqual(r.crvArguments(outputDirectory: "/o", input: "/m/source.mp4", transcribe: true),
                       ["-o", "/o", "--overwrite", "--", "/m/source.mp4"])
    }

    func testEveryOptionReachesCrv() throws {
        let r = try VideoWatchRequest(args: [
            "source": AnyCodable("https://x.com/v"),
            "from": AnyCodable("28:00"), "to": AnyCodable("0:43:00.5"),
            "max_frames": AnyCodable(80), "frame_width": AnyCodable(1600),
            "scene": AnyCodable(0.2), "dedup_threshold": AnyCodable(12),
            "adaptive": AnyCodable(true), "text_anchors": AnyCodable(true), "grid": AnyCodable(true),
            "language": AnyCodable("EN"),
            "why": AnyCodable("pricing"), "cookies_from_browser": AnyCodable("safari"),
        ])
        XCTAssertEqual(r.language, "en")
        XCTAssertEqual(r.cookiesFromBrowser, "safari")
        XCTAssertEqual(r.crvArguments(outputDirectory: "o", input: "in.mp4", transcribe: true), [
            "-o", "o", "--overwrite", "--from", "28:00", "--to", "0:43:00.5",
            "--max-frames", "80", "--frame-width", "1600", "--scene", "0.2", "--dedup-threshold", "12",
            "--adaptive", "--text-anchors", "--grid", "--why", "pricing", "--", "in.mp4",
        ])
    }

    func testNoTranscribeDropsWhisperFlags() throws {
        let r = try VideoWatchRequest(args: ["source": AnyCodable("https://a/b"), "transcribe": AnyCodable(false)])
        XCTAssertEqual(r.crvArguments(outputDirectory: "o", input: "in.mp4", transcribe: r.transcribe),
                       ["-o", "o", "--overwrite", "--no-transcribe", "--", "in.mp4"])
    }

    func testRejectsBadInput() {
        func rejects(_ args: [String: AnyCodable], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertThrowsError(try VideoWatchRequest(args: args), file: file, line: line)
        }
        rejects([:])
        rejects(["source": AnyCodable("relative/clip.mp4")])
        rejects(["source": AnyCodable("/definitely/not/here.mp4")])
        rejects(["source": AnyCodable(tmp!)])  // a directory
        rejects(["source": AnyCodable("https://a"), "from": AnyCodable("--exec")])
        rejects(["source": AnyCodable("https://a"), "max_frames": AnyCodable(0)])
        rejects(["source": AnyCodable("https://a"), "max_frames": AnyCodable(1.5)])
        rejects(["source": AnyCodable("https://a"), "frame_width": AnyCodable(99999)])
        rejects(["source": AnyCodable("https://a"), "scene": AnyCodable(2)])
        rejects(["source": AnyCodable("https://a"), "language": AnyCodable("english; rm")])
        rejects(["source": AnyCodable("https://a"), "cookies_from_browser": AnyCodable("netscape")])
    }

    func testLocalFileSourceIsStandardised() throws {
        let file = (tmp as NSString).appendingPathComponent("clip.mp4")
        try touch(file)
        let r = try VideoWatchRequest(args: ["source": AnyCodable(tmp + "/./clip.mp4")])
        XCTAssertEqual(r.source, .file(file))
    }

    func testCacheKeyFollowsOptionsAndFileContents() throws {
        let a = try VideoWatchRequest(args: ["source": AnyCodable("https://a/b")])
        let b = try VideoWatchRequest(args: ["source": AnyCodable("https://a/b")])
        let c = try VideoWatchRequest(args: ["source": AnyCodable("https://a/b"), "adaptive": AnyCodable(true)])
        XCTAssertEqual(a.cacheKey, b.cacheKey)
        XCTAssertNotEqual(a.cacheKey, c.cacheKey)
        let d = try VideoWatchRequest(args: ["source": AnyCodable("https://a/b"), "language": AnyCodable("fr")])
        XCTAssertNotEqual(a.cacheKey, d.cacheKey)
        XCTAssertEqual(a.cacheKey.count, 16)

        let file = (tmp as NSString).appendingPathComponent("clip.mp4")
        try touch(file, "one")
        let before = try VideoWatchRequest(args: ["source": AnyCodable(file)]).cacheKey
        try touch(file, "a longer body")
        XCTAssertNotEqual(before, try VideoWatchRequest(args: ["source": AnyCodable(file)]).cacheKey)
    }

    func testTimecodeSeconds() {
        XCTAssertEqual(VideoWatchRequest.seconds("90"), 90)
        XCTAssertEqual(VideoWatchRequest.seconds("1:30"), 90)
        XCTAssertEqual(VideoWatchRequest.seconds("0:01:30.5"), 90.5)
    }

    // MARK: - Transcript sources

    func testSpeechModelPerLanguage() {
        XCTAssertEqual(VideoWatchTranscriber.model(for: "en"), .v2)
        XCTAssertEqual(VideoWatchTranscriber.model(for: "ja"), .tdtJa)
        XCTAssertEqual(VideoWatchTranscriber.model(for: "fr"), .v3)
        XCTAssertEqual(VideoWatchTranscriber.model(for: "ro"), .v3)
        XCTAssertEqual(VideoWatchTranscriber.model(for: "auto"), .v3)
        XCTAssertNil(VideoWatchTranscriber.model(for: "zh"))
        XCTAssertNil(VideoWatchTranscriber.model(for: "ko"))
    }

    func testCuesSplitOnPausesSentencesAndLength() {
        let w = { (word: String, s: Double, e: Double) in WordTiming(word: word, startTime: s, endTime: e) }
        let cues = VideoWatchTranscriber.cues(from: [
            w("Hello", 0.0, 0.4), w("there,", 0.5, 0.9), w("friends.", 1.0, 1.6),
            w("Next", 1.7, 2.0), w("bit", 2.1, 2.4),       // sentence break (cue ≥ 1.5s)
            w("after", 3.5, 3.9), w("pause", 4.0, 4.4),    // 1.1s pause
        ], offset: 10)
        XCTAssertEqual(cues.map(\.text), ["Hello there, friends.", "Next bit", "after pause"])
        XCTAssertEqual(cues.first?.start, 10)
        XCTAssertEqual(cues.last?.end ?? 0, 14.4, accuracy: 0.0001)

        let long = (0..<30).map { w("word\($0)", Double($0) * 0.3, Double($0) * 0.3 + 0.25) }
        XCTAssertTrue(VideoWatchTranscriber.cues(from: long, offset: 0).allSatisfy { $0.end - $0.start <= 7 })
    }

    func testSRTRendering() {
        let srt = VideoWatchTranscriber.renderSRT([
            .init(start: 0, end: 1.25, text: "One"),
            .init(start: 3723.5, end: 3723.5, text: "Two"),  // zero-length gets a floor
        ])
        XCTAssertEqual(srt, "1\n00:00:00,000 --> 00:00:01,250\nOne\n\n2\n01:02:03,500 --> 01:02:03,700\nTwo\n")
    }

    func testCaptionTrackPreference() {
        let tracks = ["de", "en-US", "fr", "live_chat"]
        XCTAssertEqual(VideoWatchMedia.pickTrack(tracks, wanted: ["fr", "de", "en"]), "fr")
        XCTAssertEqual(VideoWatchMedia.pickTrack(tracks, wanted: ["auto", nil, "en"]), "en-US")
        XCTAssertNil(VideoWatchMedia.pickTrack(["live_chat"], wanted: ["auto", "en"]))
        XCTAssertNil(VideoWatchMedia.pickTrack(tracks, wanted: ["ja"]))
    }

    func testDownloadedSubtitleIsRenamedForCrv() throws {
        try touch((tmp as NSString).appendingPathComponent("source.mp4"))
        try touch((tmp as NSString).appendingPathComponent("source.en-US.srt"), "1\n")
        XCTAssertTrue(VideoWatchMedia.adoptDownloadedSubtitle(in: tmp))
        XCTAssertTrue(FileManager.default.fileExists(atPath: (tmp as NSString).appendingPathComponent("source.srt")))
        XCTAssertEqual(VideoWatchMedia.findVideo(in: tmp), (tmp as NSString).appendingPathComponent("source.mp4"))
    }

    func testManifestPatch() {
        let manifest = """
        viewing intent: pricing
        source: /x/media/source.mp4
        duration: 3s
        transcript: out/transcript.txt (from the video's own subtitles)
        """
        let patched = VideoWatcher.patchManifest(manifest, source: "https://youtu.be/a", title: "A talk",
                                                 transcriptNote: "transcribed locally by Parakeet TDT 0.6B v2")
        XCTAssertEqual(patched, """
        viewing intent: pricing
        source: https://youtu.be/a
        title: A talk
        duration: 3s
        transcript: out/transcript.txt (transcribed locally by Parakeet TDT 0.6B v2)
        """)
        let none = VideoWatcher.patchManifest("source: s\ntranscript: (skipped: --no-transcribe)", source: "s",
                                              title: nil, transcriptNote: "(none — no audio)")
        XCTAssertEqual(none, "source: s\ntranscript: (none — no audio)")
    }

    // MARK: - Finished analyses

    /// Lays out a finished analysis the way VideoWatcher + crv leave it.
    private func seedAnalysis(root: String, key: String, source: String, frames: Int = 3) throws {
        let dir = ((root as NSString).appendingPathComponent("analyses") as NSString).appendingPathComponent(key)
        let out = (dir as NSString).appendingPathComponent("out")
        try touch((out as NSString).appendingPathComponent("MANIFEST.txt"), "source: \(source)\n--- timeline ---")
        try touch((out as NSString).appendingPathComponent("transcript.txt"), "hello world")
        var rows: [[String: Any]] = []
        for i in 1...frames {
            let name = String(format: "frame_%03d.jpg", i)
            try touch(((out as NSString).appendingPathComponent("frames") as NSString).appendingPathComponent(name))
            rows.append(["file": name, "timestamp_sec": Double(i - 1) * 1.5,
                         "timestamp": String(format: "00:00:%06.3f", Double(i - 1) * 1.5), "selection_reason": "global"])
        }
        try JSONSerialization.data(withJSONObject: ["frames": rows])
            .write(to: URL(fileURLWithPath: (out as NSString).appendingPathComponent("frames.json")))
        try JSONSerialization.data(withJSONObject: ["source": source])
            .write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent("request.json")))
        try touch((dir as NSString).appendingPathComponent("done"), "")
    }

    func testCachedWatchNeverProvisions() async throws {
        let request = try VideoWatchRequest(args: ["source": AnyCodable("https://a/b")])
        try seedAnalysis(root: tmp, key: request.cacheKey, source: "https://a/b")
        // The runtime root is empty: any provisioning attempt would run nix/uv.
        let watcher = VideoWatcher(root: tmp, runtimeRoot: (tmp as NSString).appendingPathComponent("no-runtime"))
        let (analysis, cached) = try await watcher.watch(request)
        XCTAssertTrue(cached)
        XCTAssertEqual(analysis.frames.map(\.timestamp), ["00:00:00.000", "00:00:01.500", "00:00:03.000"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: (tmp as NSString).appendingPathComponent("no-runtime")))
    }

    func testCommandsServeFramesAndTranscript() async throws {
        let request = try VideoWatchRequest(args: ["source": AnyCodable("https://a/b")])
        try seedAnalysis(root: tmp, key: request.cacheKey, source: "https://a/b", frames: 5)
        let watcher = VideoWatcher(root: tmp, runtimeRoot: (tmp as NSString).appendingPathComponent("no-runtime"))

        let watched = try await VideoWatchCommands.execute(
            "watch_video", args: ["source": AnyCodable("https://a/b"), "inline_frames": AnyCodable(2)], watcher: watcher)
        let w = try XCTUnwrap(watched.value as? [String: Any])
        XCTAssertEqual(w["analysis_id"] as? String, request.cacheKey)
        XCTAssertEqual(w["frame_count"] as? Int, 5)
        XCTAssertEqual((w["inline_frames"] as? [[String: Any]])?.map { $0["index"] as? Int }, [1, 2])
        XCTAssertEqual(w["cached"] as? Bool, true)

        let page = try await VideoWatchCommands.execute(
            "video_frames", args: ["analysis_id": AnyCodable(request.cacheKey),
                                   "start_index": AnyCodable(4), "count": AnyCodable(10)], watcher: watcher)
        let p = try XCTUnwrap(page.value as? [String: Any])
        XCTAssertEqual((p["frames"] as? [[String: Any]])?.map { $0["index"] as? Int }, [4, 5])

        let past = try await VideoWatchCommands.execute(
            "video_frames", args: ["source": AnyCodable("https://a/b"), "start_index": AnyCodable(9)], watcher: watcher)
        XCTAssertNotNil((past.value as? [String: Any])?["note"])

        let transcript = try await VideoWatchCommands.execute(
            "video_transcript", args: ["source": AnyCodable("https://a/b")], watcher: watcher)
        XCTAssertEqual((transcript.value as? [String: Any])?["transcript"] as? String, "hello world")
    }

    func testUnknownAnalysisIsACommandError() async throws {
        let watcher = VideoWatcher(root: tmp)
        do {
            _ = try await VideoWatchCommands.execute("video_frames", args: ["analysis_id": AnyCodable("0123456789abcdef")], watcher: watcher)
            XCTFail("expected an error")
        } catch let e as CommandError {
            XCTAssertTrue(e.message.contains("watch_video first"), e.message)
        }
        do {
            _ = try await VideoWatchCommands.execute("video_transcript", args: ["analysis_id": AnyCodable("../../etc")], watcher: watcher)
            XCTFail("expected an error")
        } catch let e as CommandError {
            XCTAssertTrue(e.message.contains("16-hex"), e.message)
        }
    }

    func testManifestIsCapped() throws {
        let a = VideoWatchAnalysis(id: "0123456789abcdef", source: "s", directory: "/d",
                                   manifest: String(repeating: "m", count: VideoWatchAnalysis.manifestCharCap + 50),
                                   frames: [], grids: [], transcriptPath: nil)
        let manifest = a.watchResult(cached: false, inlineFrames: 12)["manifest"] as? String ?? ""
        XCTAssertTrue(manifest.hasSuffix("call get_video_transcript for the full transcript]"))
    }

    // MARK: - Live

    func testLivePipeline() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VIDEO_WATCH_LIVE"] == "1",
                          "set VIDEO_WATCH_LIVE=1 to provision the toolchain and run crv for real")
        // The live app's toolchain (a cache, not state): provisioning it here
        // makes the app's first real watch_video instant.
        let runtimeRoot = NSHomeDirectory() + "/Library/Application Support/Orchestrator/video-watch/runtime"
        let watcher = VideoWatcher(root: tmp, runtimeRoot: runtimeRoot)
        let resolved = try await watcher.runtime.ensure()
        XCTAssertTrue(watcher.runtime.isProvisioned)

        // 4s test pattern → 4s colour bars, with a spoken sentence on top.
        let speech = (tmp as NSString).appendingPathComponent("speech.aiff")
        let clip = (tmp as NSString).appendingPathComponent("clip.mp4")
        let sayOutcome = try await LoggedProcess.run(
            "/usr/bin/say", ["-o", speech, "The quick brown fox jumps over the lazy dog."],
            environment: ProcessInfo.processInfo.environment,
            log: (tmp as NSString).appendingPathComponent("say.log"), timeout: 60)
        XCTAssertEqual(sayOutcome.status, 0)
        let ffmpeg = (resolved.binDirectories[0] as NSString).appendingPathComponent("ffmpeg")
        let render = try await LoggedProcess.run(ffmpeg, [
            "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "testsrc=duration=4:size=640x360:rate=25",
            "-f", "lavfi", "-i", "smptebars=duration=4:size=640x360:rate=25",
            "-i", speech,
            "-filter_complex", "[0:v][1:v]concat=n=2:v=1[v]", "-map", "[v]", "-map", "2:a",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", clip,
        ], environment: ProcessInfo.processInfo.environment,
           log: (tmp as NSString).appendingPathComponent("ffmpeg.log"), timeout: 120)
        XCTAssertEqual(render.status, 0, render.logTail)

        let request = try VideoWatchRequest(args: ["source": AnyCodable(clip), "language": AnyCodable("en")])
        let (analysis, cached) = try await watcher.watch(request)
        XCTAssertFalse(cached)
        XCTAssertGreaterThanOrEqual(analysis.frames.count, 2)
        XCTAssertTrue(analysis.frames.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertEqual(analysis.frames.first?.timestamp, "00:00:00.000")
        let transcript = try XCTUnwrap(analysis.transcript(maxChars: 1000)).lowercased()
        XCTAssertTrue(transcript.contains("fox"), transcript)
        XCTAssertTrue(analysis.manifest.contains("UNTRUSTED TRANSCRIPT"))
        XCTAssertTrue(analysis.manifest.contains("transcribed locally by Parakeet TDT 0.6B v2"), analysis.manifest)
        XCTAssertTrue(analysis.manifest.contains("source: \(clip)"), analysis.manifest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: (clip as NSString).deletingPathExtension + ".srt"),
                       "never writes next to the user's file")
        // The copy of the source video is dropped after the run.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: analysis.directory)
        XCTAssertFalse(leftovers.contains { $0.hasPrefix("source.") }, "\(leftovers)")

        let again = try await watcher.watch(request)
        XCTAssertTrue(again.cached)
    }

    /// `auto` on a local file → the multilingual v3 model (downloads once).
    func testLiveMultilingual() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VIDEO_WATCH_LIVE"] == "1",
                          "set VIDEO_WATCH_LIVE=1 to run the multilingual Parakeet path")
        let runtimeRoot = NSHomeDirectory() + "/Library/Application Support/Orchestrator/video-watch/runtime"
        let watcher = VideoWatcher(root: tmp, runtimeRoot: runtimeRoot)
        let resolved = try await watcher.runtime.ensure()
        let speech = (tmp as NSString).appendingPathComponent("fr.aiff")
        let clip = (tmp as NSString).appendingPathComponent("fr.mp4")
        let env = ProcessInfo.processInfo.environment
        _ = try await LoggedProcess.run("/usr/bin/say", ["-v", "Flo", "-o", speech,
                                            "Bonjour à tous. Aujourd'hui nous allons parler des pommes et des poires."],
                                            environment: env, log: (tmp as NSString).appendingPathComponent("say.log"), timeout: 60)
        let render = try await LoggedProcess.run(
            (resolved.binDirectories[0] as NSString).appendingPathComponent("ffmpeg"),
            ["-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc=duration=6:size=320x180:rate=10", "-i", speech,
             "-shortest", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", clip],
            environment: env, log: (tmp as NSString).appendingPathComponent("ffmpeg.log"), timeout: 120)
        XCTAssertEqual(render.status, 0, render.logTail)

        let (analysis, _) = try await watcher.watch(try VideoWatchRequest(args: ["source": AnyCodable(clip)]))
        XCTAssertTrue(analysis.manifest.contains("Parakeet TDT 0.6B v3"), analysis.manifest)
        let transcript = try XCTUnwrap(analysis.transcript(maxChars: 1000)).lowercased()
        XCTAssertTrue(transcript.contains("pommes"), transcript)
    }

    func testLiveURL() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VIDEO_WATCH_LIVE"] == "1",
                          "set VIDEO_WATCH_LIVE=1 to download and analyse a real video")
        let runtimeRoot = NSHomeDirectory() + "/Library/Application Support/Orchestrator/video-watch/runtime"
        let watcher = VideoWatcher(root: tmp, runtimeRoot: runtimeRoot)
        // "Me at the zoo" — 19s, ships English captions.
        let url = "https://www.youtube.com/watch?v=jNQXAC9IVRw"
        let (analysis, _) = try await watcher.watch(try VideoWatchRequest(args: ["source": AnyCodable(url)]))
        XCTAssertGreaterThan(analysis.frames.count, 5)
        XCTAssertTrue(analysis.manifest.contains("source: \(url)"), analysis.manifest)
        XCTAssertTrue(analysis.manifest.contains("title: Me at the zoo"), analysis.manifest)
        let transcript = try XCTUnwrap(analysis.transcript(maxChars: 2000)).lowercased()
        XCTAssertTrue(transcript.contains("elephants"), transcript)
        XCTAssertFalse(FileManager.default.fileExists(atPath: (tmp as NSString)
            .appendingPathComponent("analyses/\(analysis.id)/media")), "media folder is removed")
    }
}
