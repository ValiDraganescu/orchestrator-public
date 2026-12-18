import AVFoundation
import Foundation

/// Small pictures of the sources for the timeline: up to 150 per source,
/// evenly spread, made once per file and kept while the app runs.
@MainActor
final class VideoThumbnails {
    private var strips: [String: (step: Double, images: [Int: CGImage])] = [:]
    private var running: Set<String> = []
    var onChange: () -> Void = {}

    func image(path: String, at time: Double) -> CGImage? {
        guard let strip = strips[path] else { return nil }
        let n = Int(time / strip.step)
        // The nearest one that is ready.
        for d in 0..<4 { if let image = strip.images[n - d] ?? strip.images[n + d] { return image } }
        return nil
    }

    func load(path: String, duration: Double) {
        guard duration > 0, running.insert(path).inserted else { return }
        let step = max(1, duration / 150)
        strips[path] = (step, [:])
        Task { [weak self] in
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: path)))
            generator.maximumSize = CGSize(width: 200, height: 200)
            generator.requestedTimeToleranceBefore = CMTime(seconds: step, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: step, preferredTimescale: 600)
            let times = stride(from: 0, to: duration, by: step).map { CMTime(seconds: $0, preferredTimescale: 600) }
            var count = 0
            for await result in generator.images(for: times) {
                guard let self else { return }
                if let image = try? result.image {
                    self.strips[path]?.images[Int((result.requestedTime.seconds / step).rounded())] = image
                }
                count += 1
                if count % 12 == 0 { self.onChange() }
            }
            self?.onChange()
        }
    }
}
