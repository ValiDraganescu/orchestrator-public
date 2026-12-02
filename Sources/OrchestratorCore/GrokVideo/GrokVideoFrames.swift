import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Stills from a generated video (start, middle, end) so the `grok_video`
/// caller can look at what it got without watching it, plus the video's
/// pixel size and length. AVFoundation, off the main actor; a file it cannot
/// read yields no frames rather than an error (the video is still returned).
enum GrokVideoFrames {
    struct Info {
        var frames: [String] = []
        var size: (Int, Int)?
        var seconds: Double?
    }

    /// Fractions of the clip the stills are taken at.
    static let positions: [Double] = [0.05, 0.5, 0.95]

    static func extract(video: String, into dir: String, prefix: String) async -> Info {
        let asset = AVURLAsset(url: URL(fileURLWithPath: video))
        var info = Info()
        guard let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds > 0 else {
            return info
        }
        info.seconds = (duration.seconds * 10).rounded() / 10
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let natural = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            let size = natural.applying(transform)
            info.size = (Int(abs(size.width).rounded()), Int(abs(size.height).rounded()))
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for (n, fraction) in positions.enumerated() {
            let time = CMTime(seconds: duration.seconds * fraction, preferredTimescale: 600)
            guard let (image, _) = try? await generator.image(at: time) else { continue }
            let path = (dir as NSString).appendingPathComponent("\(prefix)-\(n + 1).jpg")
            guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                             UTType.jpeg.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            if CGImageDestinationFinalize(dest) { info.frames.append(path) }
        }
        return info
    }
}
