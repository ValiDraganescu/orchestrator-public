import AVFoundation
import CryptoKit
import Foundation

/// The final file's picture in parts kept between renders: one per scene (a
/// long stretch with no scene cut in it is cut at clips, about every 20 s),
/// each a picture-only file in the cache named by everything drawn in it. A
/// render makes only the parts whose drawing changed, several at once, and
/// the sound of the whole range in one go; `tools/render` joins them with
/// ffmpeg's concat (copied, not encoded again) under the sound.
///
/// Not joined here: each part starts with the encoder's B-frame delay in an
/// edit list, and a file joined by AVFoundation keeps one edit per part,
/// which ffmpeg (the loudness pass, and most sites' pipelines) reads as 90
/// extra frames in a 46 s video. ffmpeg's concat writes one plain stream.
///
/// A part's key is what is drawn in it, with times from the part's start: the
/// engine itself, the canvas and render size, and every main clip, layer and
/// blur that shows in it (their recordings and pictures by path, size and
/// date). So a scene stays rendered when the scenes before it change length,
/// and only the parts a change shows in are made again. The sound is never
/// kept: it is quick, and its fades and ducks reach across parts.
public enum VideoSegments {
    struct Part: Sendable {
        let first: Int64
        let end: Int64
        let key: String
        let label: String
    }

    public struct Report: Sendable {
        public var scene: VideoScene
        /// The parts' files in order, and the sound (nil when the video has none).
        public var files: [URL]
        public var sound: URL?
        /// Seconds: the video's, or the scene's.
        public var length: Double
        public var made: Int
        public var kept: Int
    }

    /// The parts of the video, or of the scene named `sceneName`, `width` pixels
    /// wide, in `cache`, and its sound in `sound`. `say` gets one line per part
    /// made or kept.
    public static func make(edit: VideoEdit, scene sceneName: String?, sound soundFile: URL, width: Double?, cache: URL, jobs: Int = 3,
                            say: @escaping @Sendable (String) -> Void) async throws -> Report {
        let reel = VideoReel.video(edit)
        let scene = VideoScene.make(edit: edit, reel: reel, withLayers: true)
        guard !scene.mains.isEmpty || !scene.layers.isEmpty else { throw VideoComposer.Failure("The edit has nothing to show yet.") }
        let fps = edit.frameRate
        let frame = { (t: Double) -> Int64 in Int64((t * fps).rounded()) }
        let total = max(1, frame(scene.duration))
        var low: Int64 = 0, high = total
        if let sceneName {
            guard let span = edit.span(named: sceneName) else { throw VideoComposer.Failure("There is no scene “\(sceneName)”.") }
            low = min(frame(span.start), total - 1)
            high = max(low + 1, min(frame(span.until), total))
        }
        let size = VideoComposer.renderSize(canvas: scene.canvas, width: width)
        let parts = plan(edit: edit, reel: reel, scene: scene, low: low, high: high, size: size)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        func file(_ part: Part) -> URL { cache.appendingPathComponent("\(Int(size.width))-\(part.key).mp4") }

        let missing = parts.filter { !FileManager.default.fileExists(atPath: file($0).path) }
        for part in parts where !missing.contains(where: { $0.key == part.key }) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file(part).path)
            say("\(part.label): kept from an earlier render")
        }
        try? FileManager.default.removeItem(at: soundFile)
        let range = CMTimeRange(start: time(low, fps), end: time(high, fps))
        let queue = PartQueue(missing)
        let hasSound = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<min(max(1, jobs), missing.count) {
                group.addTask {
                    // One composition per worker, used for each part it takes.
                    let build = try await VideoComposer.build(edit: edit, reel: reel, withLayers: true, width: width, sound: false)
                    while let part = await queue.next() {
                        let started = Date()
                        try await export(build, from: time(part.first, fps), to: time(part.end, fps), to: file(part))
                        say(String(format: "%@: made in %.0f s", part.label, Date().timeIntervalSince(started)))
                    }
                    withExtendedLifetime(build) {}
                    return false
                }
            }
            group.addTask { try await exportSound(edit: edit, reel: reel, range: range, to: soundFile) }
            var sound = false
            for try await made in group { sound = sound || made }
            return sound
        }
        prune(cache, keeping: Set(parts.map { file($0).lastPathComponent }), whole: sceneName == nil, width: Int(size.width))
        return Report(scene: scene, files: parts.map(file), sound: hasSound ? soundFile : nil, length: range.duration.seconds,
                      made: missing.count, kept: parts.count - missing.count)
    }

    // MARK: The parts

    private static func time(_ frame: Int64, _ fps: Double) -> CMTime {
        let whole = fps.rounded()
        if abs(fps - whole) < 0.0001, whole > 0 { return CMTime(value: frame * 1000, timescale: CMTimeScale(whole * 1000)) }
        return CMTime(seconds: Double(frame) / fps, preferredTimescale: 60_000)
    }

    /// Cut at each scene's start, and inside a long stretch at clip starts
    /// chosen by the clips themselves: a clip whose own hash says so (about
    /// one in three) when the part has 10 s and leaves at least 8 s, or any
    /// clip once the part reaches 40 s. Chosen by content, not by time since
    /// the video's start, a cut stays where it was when a clip before it
    /// changes length, so the parts after it are kept (as rsync chunks).
    static func plan(edit: VideoEdit, reel: VideoReel, scene: VideoScene, low: Int64, high: Int64, size: CGSize) -> [Part] {
        let fps = edit.frameRate
        let frame = { (t: Double) -> Int64 in Int64((t * fps).rounded()) }
        var cuts = Set([low, high])
        for span in edit.sceneSpans where frame(span.start) > low && frame(span.start) < high { cuts.insert(frame(span.start)) }
        // A clip's own hash, the same in every run (Swift's `Hasher` is seeded per process).
        func chosen(_ p: VideoReel.Piece) -> Bool {
            let text = "\(p.src) \(String(format: "%.3f", p.start)) \(String(format: "%.3f", p.end))"
            return text.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 } % 3 == 0
        }
        let starts = reel.pieces.filter { $0.overlap == 0 }.map { (frame($0.at), chosen($0)) }.sorted { $0.0 < $1.0 }
        var bounds: [Int64] = [low]
        let fixed = cuts.sorted()
        for (a, b) in zip(fixed, fixed.dropFirst()) {
            var from = a
            for (s, pick) in starts where s > from && Double(b - s) >= 8 * fps {
                let since = Double(s - from)
                if (pick && since >= 10 * fps) || since >= 40 * fps { bounds.append(s); from = s }
            }
            bounds.append(b)
        }
        let engine = engineStamp
        let ranges = zip(bounds, bounds.dropFirst()).filter { $0.1 > $0.0 }
        // A part is its scene's when it starts in it (scenes overlap by a transition: the later one's).
        let homes = ranges.map { edit.scene(at: (Double($0.0) + 0.5) / fps)?.name }
        var parts: [Part] = []
        for (i, (a, b)) in ranges.enumerated() {
            let from = Double(a) / fps, to = Double(b) / fps
            let mine = homes.indices.filter { homes[$0] == homes[i] }
            let piece = mine.count > 1 ? ", part \((mine.firstIndex(of: i) ?? 0) + 1) of \(mine.count)" : ""
            let label = homes[i].map { "scene “\($0)”\(piece)" } ?? "\(VideoClock.text(from))–\(VideoClock.text(to))"
            let text = describe(edit: edit, scene: scene, from: from, to: to, size: size, engine: engine)
            let key = SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
            parts.append(Part(first: a, end: b, key: key, label: label))
        }
        return parts
    }

    /// Everything that is drawn between `from` and `to`, with times from `from`.
    static func describe(edit: VideoEdit, scene: VideoScene, from: Double, to: Double, size: CGSize, engine: String) -> String {
        func at(_ t: Double) -> String { String(format: "%.5f", t - from) }
        func n(_ v: Double) -> String { String(format: "%.5f", v) }
        func stamp(_ path: String) -> String {
            let a = try? FileManager.default.attributesOfItem(atPath: path)
            let size = (a?[.size] as? NSNumber)?.int64Value ?? -1
            let date = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(path) \(size) \(n(date))"
        }
        func path(_ src: String) -> String { edit.sources[src].map(edit.resolve) ?? src }
        func content(_ item: VideoScene.Item) -> String? {
            switch item.content {
            case .video(let src, let start, let speed): return "video \(stamp(path(src))) from \(n(start)) speed \(n(speed))"
            case .image(let file): return "image \(stamp(file))"
            case .text(let spec): return "text \(spec)"
            case .color(let color): return "color \(color)"
            case .sound: return nil
            }
        }
        var lines = [
            "engine \(engine)",
            "canvas \(scene.canvas.width)x\(scene.canvas.height) render \(size.width)x\(size.height) fps \(n(scene.frameRate)) background \(scene.background)",
            "length \(n(to - from))",
        ]
        var shown: [(src: String, start: Double, end: Double)] = []
        // Main clips as they are: a transition's progress counts from the incoming clip's start.
        for item in scene.mains where item.at < to && item.end > from {
            guard let what = content(item) else { continue }
            lines.append("main \(what) at \(at(item.at)) length \(n(item.length)) transition \(item.transition ?? "-") \(n(item.overlap)) place \(item.place)")
            if case .video(let src, let start, let speed) = item.content { shown.append((src, start, start + item.length * speed)) }
        }
        // A layer by what of it shows here: its frames' window (a video's by the recording's moment at its start),
        // and its own start and end only when the drawing reads them (keys until the last one, an entrance or exit
        // in the part, a ticker, a slow zoom). So a layer over the whole video doesn't tie every part to the
        // video's length.
        for item in scene.layers where item.at < to && item.end > from {
            guard var what = content(item) else { continue }
            let place = item.place, shownFrom = max(item.at, from), shownTo = min(item.end, to)
            if case .video(let src, let start, let speed) = item.content {
                let moment = start + (shownFrom - item.at) * speed
                what = "video \(stamp(path(src))) from \(n(moment)) speed \(n(speed))"
                shown.append((src, moment, moment + (shownTo - shownFrom) * speed))
            }
            let zoom = place.effects?.contains { $0.type == "zoom" } ?? false
            let keyed = place.keys?.map(\.t).max().map { item.origin + $0 > from } ?? false
            let entering = place.enter.map { item.origin + $0.duration > from } ?? false
            let leaving = place.exit.map { item.finish - $0.duration < to } ?? false
            let timing = (keyed || entering || item.scroll != nil || zoom ? " origin \(at(item.origin))" : "")
                + (leaving || zoom ? " finish \(at(item.finish))" : "")
            lines.append("layer \(what) shown \(at(shownFrom))…\(at(shownTo))\(timing) scroll \(item.scroll.map(n) ?? "-") place \(place)")
        }
        for blur in scene.blurs where shown.contains(where: { $0.src == blur.src && blur.start <= $0.end && blur.end >= $0.start }) {
            lines.append("blur \(blur)")
        }
        return lines.joined(separator: "\n")
    }

    /// This engine: a new build of it may draw differently.
    static let engineStamp: String = {
        let exe = Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""
        let a = try? FileManager.default.attributesOfItem(atPath: exe)
        let size = (a?[.size] as? NSNumber)?.int64Value ?? 0
        let date = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(size)-\(Int64(date))-\(VideoKernels.stamp)"
    }()

    private actor PartQueue {
        private var parts: [Part]
        init(_ parts: [Part]) { self.parts = parts }
        func next() -> Part? { parts.isEmpty ? nil : parts.removeFirst() }
    }

    // MARK: Making, joining, keeping

    private static func export(_ build: VideoBuild, from: CMTime, to: CMTime, to file: URL) async throws {
        guard let session = AVAssetExportSession(asset: build.composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw VideoComposer.Failure("This Mac can't export the video.")
        }
        session.videoComposition = build.videoComposition
        session.timeRange = CMTimeRange(start: from, end: to)
        // Written beside it and moved in whole: a stopped render leaves no half part to be used.
        let partial = file.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: partial) }
        try await session.export(to: partial, as: .mp4)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: partial, to: file)
    }

    /// The sound of `range`, with the whole video's mix. False when there is none.
    private static func exportSound(edit: VideoEdit, reel: VideoReel, range: CMTimeRange, to file: URL) async throws -> Bool {
        let build = try await VideoComposer.build(edit: edit, reel: reel, withLayers: true, sound: true)
        guard !build.composition.tracks(withMediaType: .audio).isEmpty else { return false }
        guard let session = AVAssetExportSession(asset: build.composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw VideoComposer.Failure("This Mac can't export the sound.")
        }
        session.audioMix = build.audioMix
        session.audioTimePitchAlgorithm = .spectral
        session.timeRange = range
        try await session.export(to: file, as: .m4a)
        withExtendedLifetime(build) {}
        return true
    }

    /// Parts no render uses go after two hours unused. The last whole render
    /// at each width stays (`last-<width>.txt`), so drafting a scene doesn't
    /// throw away the full-size video.
    private static func prune(_ cache: URL, keeping now: Set<String>, whole: Bool, width: Int) {
        let fm = FileManager.default
        if whole { try? now.sorted().joined(separator: "\n").write(to: cache.appendingPathComponent("last-\(width).txt"), atomically: true, encoding: .utf8) }
        guard let names = try? fm.contentsOfDirectory(atPath: cache.path) else { return }
        var kept = now
        for name in names where name.hasPrefix("last-") && name.hasSuffix(".txt") {
            let list = (try? String(contentsOf: cache.appendingPathComponent(name), encoding: .utf8)) ?? ""
            kept.formUnion(list.split(separator: "\n").map(String.init))
        }
        let cutoff = Date().addingTimeInterval(-2 * 3600)
        for name in names where name.hasSuffix(".mp4") && !kept.contains(name) {
            let path = cache.appendingPathComponent(name).path
            let date = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date ?? .distantPast
            // A dot file is a part being written by another render, or one that stopped.
            if name.hasPrefix(".") ? date < Date().addingTimeInterval(-6 * 3600) : date < cutoff { try? fm.removeItem(atPath: path) }
        }
    }
}
