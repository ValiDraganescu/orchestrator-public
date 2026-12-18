import AVFoundation
import CoreImage
import Foundation

/// What the player, the stills and the final file are made from: a
/// composition of every recording the scene uses, the compositor that draws
/// the scene over its frames, and the sound mixed with its fades.
public struct VideoBuild: @unchecked Sendable {
    public let composition: AVMutableComposition
    public let videoComposition: AVMutableVideoComposition
    public let audioMix: AVMutableAudioMix
    public let scene: VideoScene
    /// Kept alive: a composition track holds its asset weakly, and without
    /// them reading fails (-11800 / -12780).
    let assets: [AVURLAsset]
}

public enum VideoComposer {
    public struct Failure: LocalizedError {
        public let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// `width`: the render width in pixels (the canvas's own by default).
    /// `withLayers` false draws the main picture only (the footage view).
    /// `sound` false leaves the sound out (the pictures of a render's parts, `VideoSegments`).
    public static func build(edit: VideoEdit, reel: VideoReel, withLayers: Bool, width: Double? = nil, sound: Bool = true) async throws -> VideoBuild {
        var scene = VideoScene.make(edit: edit, reel: reel, withLayers: withLayers)
        guard !scene.mains.isEmpty || !scene.layers.isEmpty else { throw Failure("The edit has nothing to show yet.") }
        let scale: CMTimeScale = 60_000
        func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: scale) }

        // The recordings and sound files, each loaded once.
        var assets: [String: AVURLAsset] = [:]
        func asset(_ path: String) throws -> AVURLAsset {
            if let hit = assets[path] { return hit }
            guard FileManager.default.fileExists(atPath: path) else {
                throw Failure("\((path as NSString).lastPathComponent) is no longer where the edit says (\(path)).")
            }
            let made = AVURLAsset(url: URL(fileURLWithPath: path), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            assets[path] = made
            return made
        }
        func path(ofSource src: String) throws -> String {
            guard let path = edit.sources[src] else { throw Failure("The edit uses “\(src)”, which isn't in its sources.") }
            return edit.resolve(path)
        }

        let composition = AVMutableComposition()
        // Tracks are shared by items that don't overlap; a transition or a
        // layer over the main picture gets another.
        var videoTracks: [(track: AVMutableCompositionTrack, end: Double)] = []
        var audioTracks: [(track: AVMutableCompositionTrack, end: Double)] = []
        func track(_ kind: AVMediaType, from: Double) throws -> AVMutableCompositionTrack {
            var pool = kind == .video ? videoTracks : audioTracks
            let index: Int
            if let free = pool.firstIndex(where: { $0.end <= from + 0.0001 }) { index = free } else {
                guard let made = composition.addMutableTrack(withMediaType: kind, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    throw Failure("Could not prepare the player.")
                }
                pool.append((made, 0))
                index = pool.count - 1
            }
            let chosen = pool[index].track
            if kind == .video { videoTracks = pool } else { audioTracks = pool }
            return chosen
        }
        func mark(_ chosen: AVMutableCompositionTrack, end: Double) {
            if let i = videoTracks.firstIndex(where: { $0.track === chosen }) { videoTracks[i].end = end }
            if let i = audioTracks.firstIndex(where: { $0.track === chosen }) { audioTracks[i].end = end }
        }
        /// Puts `range` of the source at `at`, stretched to `length`.
        func place(_ source: AVAssetTrack, range: CMTimeRange, at: Double, length: Double, on target: AVMutableCompositionTrack) throws {
            let end = target.timeRange.end
            if end.seconds < at - 0.0001 {
                target.insertEmptyTimeRange(CMTimeRange(start: end, end: time(at)))
            }
            try target.insertTimeRange(range, of: source, at: time(at))
            let placed = CMTimeRange(start: time(at), duration: range.duration)
            if abs(range.duration.seconds - length) > 0.0005 { target.scaleTimeRange(placed, toDuration: time(length)) }
        }

        var envelopes: [ObjectIdentifier: (track: AVMutableCompositionTrack, points: [(Double, Double)])] = [:]
        let mic = edit.mic ?? 0

        func addVideo(_ item: inout VideoScene.Item, src: String, start: Double, speed: Double) async throws {
            let file = try asset(try path(ofSource: src))
            guard let source = try await file.loadTracks(withMediaType: .video).first else {
                throw Failure("\(src) has no picture.")
            }
            let available = try await file.load(.duration).seconds
            let wanted = item.length * speed
            let range = CMTimeRange(start: time(start), end: time(min(available, start + wanted)))
            guard range.duration.seconds > 0 else { scene.warnings.append("\(src) at \(start) s is past its end"); return }
            let target = try track(.video, from: item.at)
            try place(source, range: range, at: item.at, length: range.duration.seconds / speed, on: target)
            mark(target, end: item.at + range.duration.seconds / speed)
            item.videoTrack = target.trackID
        }

        func addSound(_ item: inout VideoScene.Item, from file: String, track number: Int, start: Double, speed: Double,
                      fadeIn: Double, fadeOut: Double) async throws {
            let a = try asset(file)
            let all = try await a.loadTracks(withMediaType: .audio)
            guard all.indices.contains(number) || !all.isEmpty else { return }
            let source = all.indices.contains(number) ? all[number] : all[0]
            let available = try await a.load(.duration).seconds
            let range = CMTimeRange(start: time(start), end: time(min(available, start + item.length * speed)))
            guard range.duration.seconds > 0.01 else { return }
            let target = try track(.audio, from: item.at)
            let length = range.duration.seconds / speed
            try place(source, range: range, at: item.at, length: length, on: target)
            mark(target, end: item.at + length)
            item.audioTrack = target.trackID
            // The volume over the item: in, held (or moved by keys), out.
            let v = item.volume, end = item.at + length
            var points: [(Double, Double)] = [(item.at, 0), (item.at + min(fadeIn, length / 2), v)]
            for key in (item.place.keys ?? []).sorted(by: { $0.t < $1.t }) {
                if let kv = key.volume, key.t > 0, key.t < length { points.append((item.at + key.t, kv)) }
            }
            let last = points.last?.1 ?? v
            points.append((max(points.last!.0, end - min(fadeOut, length / 2)), last))
            points.append((end, 0))
            envelopes[ObjectIdentifier(target), default: (target, [])].points += points
        }

        for i in scene.mains.indices {
            guard case .video(let src, let start, let speed) = scene.mains[i].content else { continue }
            try await addVideo(&scene.mains[i], src: src, start: start, speed: speed)
        }
        for i in scene.mains.indices where sound && scene.mains[i].soundSource != nil {
            guard case .video(let src, let start, _) = scene.mains[i].content else { continue }
            let next = scene.mains.indices.contains(i + 1) ? scene.mains[i + 1] : nil
            let item = scene.mains[i]
            let fadeIn = item.transition != nil ? item.overlap : 0.012
            let fadeOut = next?.transition != nil ? next!.overlap : 0.012
            try await addSound(&scene.mains[i], from: try path(ofSource: src), track: mic, start: start, speed: 1, fadeIn: fadeIn, fadeOut: fadeOut)
        }
        for i in scene.layers.indices {
            let item = scene.layers[i]
            switch item.content {
            case .video(let src, let start, let speed):
                try await addVideo(&scene.layers[i], src: src, start: start, speed: speed)
                if sound, item.volume > 0, speed == 1 {
                    try await addSound(&scene.layers[i], from: try path(ofSource: src), track: mic, start: start, speed: 1,
                                       fadeIn: item.fade.in, fadeOut: item.fade.out)
                }
            case .sound:
                guard sound, let from = item.soundSource else { continue }
                let file = edit.sources[from].map(edit.resolve) ?? from
                let layer = edit.allLayers.indices.contains(item.index) ? edit.allLayers[item.index] : nil
                try await addSound(&scene.layers[i], from: file, track: edit.sources[from] != nil ? mic : 0,
                                   start: layer?.start ?? 0, speed: 1, fadeIn: item.fade.in, fadeOut: item.fade.out)
            default:
                break
            }
        }

        // Every track as long as the scene, so pictures and text after the
        // last recording still play.
        if videoTracks.isEmpty, let made = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            videoTracks.append((made, 0))
        }
        let total = time(scene.duration)
        for (t, _) in videoTracks where t.timeRange.end < total {
            t.insertEmptyTimeRange(CMTimeRange(start: t.timeRange.end, end: total))
        }
        // A composition ends with its last real media: empty time at the end
        // doesn't count. A track of its own, never drawn, carries a sliver of
        // a recording stretched to the end, so text and pictures after the
        // footage stay in the file.
        if composition.duration < total - time(0.0005) {
            let filler = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            let anyVideo = scene.mains.first ?? scene.layers.first { if case .video = $0.content { return true }; return false }
            if let filler, case .video(let src, _, _)? = anyVideo?.content,
               let source = try await asset(try path(ofSource: src)).loadTracks(withMediaType: .video).first {
                let from = composition.duration
                try filler.insertTimeRange(CMTimeRange(start: .zero, duration: time(0.05)), of: source, at: from)
                filler.scaleTimeRange(CMTimeRange(start: from, duration: time(0.05)), toDuration: total - from)
            } else {
                scene.warnings.append("the video ends with its last recording: an edit with no recording at all can't be made yet")
            }
        }

        let mix = AVMutableAudioMix()
        mix.inputParameters = envelopes.values.map { entry in
            let params = AVMutableAudioMixInputParameters(track: entry.track)
            var last = -1.0
            let points = entry.points.sorted { $0.0 < $1.0 }
            params.setVolume(0, at: .zero)
            for (a, b) in zip(points, points.dropFirst()) where b.0 > a.0 + 0.0005 && a.0 >= last {
                params.setVolumeRamp(fromStartVolume: Float(a.1), toEndVolume: Float(b.1), timeRange: CMTimeRange(start: time(a.0), end: time(b.0)))
                last = b.0
            }
            return params
        }

        let renderSize = Self.renderSize(canvas: scene.canvas, width: width)
        let painter = VideoPainter(scene: scene)
        let instruction = VideoInstruction(timeRange: CMTimeRange(start: .zero, duration: composition.duration),
                                           tracks: videoTracks.map(\.track.trackID), painter: painter)
        let video = AVMutableVideoComposition()
        video.customVideoCompositorClass = VideoCompositor.self
        video.instructions = [instruction]
        video.renderSize = renderSize
        video.frameDuration = CMTime(value: 1, timescale: CMTimeScale(min(120, max(1, edit.frameRate.rounded()))))
        video.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        video.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        video.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        return VideoBuild(composition: composition, videoComposition: video, audioMix: mix, scene: scene, assets: Array(assets.values))
    }
}

extension VideoComposer {
    /// The size frames are drawn at: `width` wide (the canvas's own by
    /// default, at most twice it), the canvas's shape, even numbers.
    public static func renderSize(canvas: CGSize, width: Double?) -> CGSize {
        let canvasWidth = Double(canvas.width)
        let renderWidth: Double = min(width ?? canvasWidth, canvasWidth * 2)
        return CGSize(width: (renderWidth / 2).rounded() * 2, height: (renderWidth * Double(canvas.height) / canvasWidth / 2).rounded() * 2)
    }
}

/// One instruction for the whole video: the scene decides what shows when.
final class VideoInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let painter: VideoPainter

    init(timeRange: CMTimeRange, tracks: [CMPersistentTrackID], painter: VideoPainter) {
        self.timeRange = timeRange
        requiredSourceTrackIDs = tracks.map { NSNumber(value: $0) }
        self.painter = painter
    }
}

/// Draws each frame of a `VideoInstruction` with its painter. AVFoundation
/// makes one per player item or export and calls it off the main thread.
final class VideoCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
    ]
    private let queue = DispatchQueue(label: "video.compositor", qos: .userInitiated)
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let space = CGColorSpace(name: CGColorSpace.itur_709)!

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async {
            autoreleasepool {
                guard let instruction = request.videoCompositionInstruction as? VideoInstruction,
                      let output = request.renderContext.newPixelBuffer() else {
                    request.finish(with: NSError(domain: "Video", code: 1, userInfo: [NSLocalizedDescriptionKey: "No frame to draw into."]))
                    return
                }
                var frames: [Int32: CIImage] = [:]
                for id in request.sourceTrackIDs {
                    let track = id.int32Value
                    if let buffer = request.sourceFrame(byTrackID: track) { frames[track] = CIImage(cvPixelBuffer: buffer) }
                }
                let size = request.renderContext.size
                let scale = size.width / instruction.painter.scene.canvas.width
                let image = instruction.painter.render(at: request.compositionTime.seconds, frames: frames, scale: scale)
                Self.context.render(image, to: output, bounds: CGRect(origin: .zero, size: size), colorSpace: Self.space)
                request.finish(withComposedVideoFrame: output)
            }
        }
    }

    func cancelAllPendingVideoCompositionRequests() {}
}
