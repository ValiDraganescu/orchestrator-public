import AVFoundation
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The finished video's stills and file, drawn exactly as the player shows it.
public enum VideoRender {
    /// Frames of the finished video at `times` (seconds), `width` pixels wide.
    public static func stills(edit: VideoEdit, at times: [Double], width: Double) async throws -> [(Double, CGImage)] {
        let build = try await VideoComposer.build(edit: edit, reel: .video(edit), withLayers: true, width: width)
        let generator = AVAssetImageGenerator(asset: build.composition)
        generator.videoComposition = build.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var out: [(Double, CGImage)] = []
        for t in times {
            let at = CMTime(seconds: min(max(0, t), max(0, build.scene.duration - 0.01)), preferredTimescale: 60_000)
            let (image, _) = try await generator.image(at: at)
            out.append((t, image))
        }
        withExtendedLifetime(build) {}
        return out
    }

    public static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw VideoComposer.Failure("Can't write \(url.path)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw VideoComposer.Failure("Can't write \(url.path)") }
    }

    /// The finished video as an H.264 file, `width` pixels wide (the canvas's own by default);
    /// `scene`: only that scene. (`VideoSegments.render` makes it in parts it keeps.)
    public static func export(edit: VideoEdit, to url: URL, width: Double?, scene name: String? = nil,
                              progress: (@Sendable (Double) -> Void)? = nil) async throws -> VideoScene {
        let build = try await VideoComposer.build(edit: edit, reel: .video(edit), withLayers: true, width: width)
        try? FileManager.default.removeItem(at: url)
        guard let session = AVAssetExportSession(asset: build.composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw VideoComposer.Failure("This Mac can't export the video.")
        }
        session.videoComposition = build.videoComposition
        session.audioMix = build.audioMix
        session.audioTimePitchAlgorithm = .spectral
        if let name {
            guard let span = edit.span(named: name) else { throw VideoComposer.Failure("There is no scene “\(name)”.") }
            session.timeRange = CMTimeRange(start: CMTime(seconds: span.start, preferredTimescale: 60_000),
                                            end: CMTime(seconds: min(span.until, build.scene.duration), preferredTimescale: 60_000))
        }
        let watch = Task {
            for await state in session.states(updateInterval: 1) {
                if case .exporting(let p) = state { progress?(p.fractionCompleted) }
            }
        }
        defer { watch.cancel() }
        try await session.export(to: url, as: .mp4)
        withExtendedLifetime(build) {}
        return build.scene
    }

    /// What the edit holds, for `orc video check`: lengths, layers, and what
    /// the engine doesn't understand.
    public static func summary(edit: VideoEdit) -> (lines: [String], warnings: [String]) {
        let reel = VideoReel.video(edit)
        let scene = VideoScene.make(edit: edit, reel: reel, withLayers: true)
        var lines = ["\(VideoClock.text(scene.duration)) long (\(String(format: "%.3f", scene.duration)) s), canvas \(Int(scene.canvas.width))×\(Int(scene.canvas.height)), \(edit.clips.count) clips"]
        let transitions = reel.pieces.filter { $0.transition != nil }
        if !transitions.isEmpty { lines.append("\(transitions.count) transitions") }
        for span in edit.sceneSpans {
            lines.append("scene \(span.number) “\(span.name)” \(VideoClock.text(span.start))–\(VideoClock.text(span.end)) (\(String(format: "%.2f", span.length)) s): \(span.clips.count) clips, \(span.layers.count) layers\(span.note.map { " — \($0)" } ?? "")")
        }
        var listed = Set<Int>()
        for item in scene.layers where listed.insert(item.index).inserted {
            let layer = edit.allLayers[item.index]
            lines.append("\(edit.layerName(item.index)) \(layer.kind) \(VideoClock.text(item.origin))–\(VideoClock.text(item.finish)): \(layer.label)")
        }
        return (lines, scene.warnings)
    }
}
