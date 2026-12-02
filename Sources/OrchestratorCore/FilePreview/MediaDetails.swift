import AVFoundation
import CoreMedia
import Foundation

/// What the file viewer shows about an audio or video file: the tags
/// (title, artist, album, artwork) and the stream (codec, size, frame rate,
/// sample rate, channels, bit rate, duration). Loaded off the main actor
/// from AVFoundation; anything a file doesn't carry is nil.
public struct MediaDetails: Equatable, Sendable {
    public var title: String?
    public var artist: String?
    public var album: String?
    public var artwork: Data?
    public var duration: Double?
    /// Video only.
    public var pixelSize: CGSize?
    public var frameRate: Double?
    public var videoCodec: String?
    public var audioCodec: String?
    public var sampleRate: Double?
    public var channels: Int?
    /// Bits per second over the whole file.
    public var bitRate: Double?
    public var byteCount: Int?

    public init() {}

    public static func load(url: URL) async -> MediaDetails {
        let asset = AVURLAsset(url: url)
        var details = MediaDetails()
        details.byteCount = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
        if let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0 {
            details.duration = duration.seconds
        }
        if let video = try? await asset.loadTracks(withMediaType: .video).first {
            if let size = try? await video.load(.naturalSize), let transform = try? await video.load(.preferredTransform) {
                let rotated = size.applying(transform)
                details.pixelSize = CGSize(width: abs(rotated.width), height: abs(rotated.height))
            }
            if let rate = try? await video.load(.nominalFrameRate), rate > 0 { details.frameRate = Double(rate) }
            if let format = try? await video.load(.formatDescriptions).first {
                details.videoCodec = codecName(CMFormatDescriptionGetMediaSubType(format))
            }
        }
        if let audio = try? await asset.loadTracks(withMediaType: .audio).first,
           let format = try? await audio.load(.formatDescriptions).first {
            details.audioCodec = codecName(CMFormatDescriptionGetMediaSubType(format))
            if let basic = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
                if basic.mSampleRate > 0 { details.sampleRate = basic.mSampleRate }
                if basic.mChannelsPerFrame > 0 { details.channels = Int(basic.mChannelsPerFrame) }
            }
        }
        if let bytes = details.byteCount, let duration = details.duration, duration > 0 {
            details.bitRate = Double(bytes * 8) / duration
        }
        if let metadata = try? await asset.load(.commonMetadata) {
            details.title = await string(metadata, .commonIdentifierTitle)
            details.artist = await string(metadata, .commonIdentifierArtist)
            details.album = await string(metadata, .commonIdentifierAlbumName)
            if let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork).first {
                details.artwork = try? await item.load(.dataValue)
            }
        }
        return details
    }

    private static func string(_ items: [AVMetadataItem], _ identifier: AVMetadataIdentifier) async -> String? {
        guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier).first,
              let value = try? await item.load(.stringValue) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// A four-char code as people know it: `avc1` → H.264, `.mp3` → MP3.
    static func codecName(_ code: FourCharCode) -> String {
        switch code {
        case kCMVideoCodecType_H264: return "H.264"
        case kCMVideoCodecType_HEVC, kCMVideoCodecType_HEVCWithAlpha: return "HEVC"
        case kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ, kCMVideoCodecType_AppleProRes422LT,
             kCMVideoCodecType_AppleProRes422Proxy, kCMVideoCodecType_AppleProRes4444, kCMVideoCodecType_AppleProRes4444XQ:
            return "ProRes"
        case kCMVideoCodecType_MPEG4Video: return "MPEG-4"
        case kCMVideoCodecType_AV1: return "AV1"
        case kCMVideoCodecType_VP9: return "VP9"
        case kCMVideoCodecType_JPEG: return "Motion JPEG"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD:
            return "AAC"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatOpus: return "Opus"
        case kAudioFormatLinearPCM: return "PCM"
        case kAudioFormatAC3: return "AC-3"
        case kAudioFormatEnhancedAC3: return "E-AC-3"
        default:
            let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((code >> $0) & 0xFF))) }
            return String(chars).trimmingCharacters(in: .whitespaces)
        }
    }

    /// The header's details line: "1920 × 1080 · 30 fps · H.264 · 0:42 ·
    /// 3.1 MB" for video, "MP3 · 44.1 kHz · stereo · 320 kbps · 3:21 ·
    /// 7.7 MB" for audio.
    public var summary: String {
        var parts: [String] = []
        if let size = pixelSize {
            parts.append("\(Int(size.width)) × \(Int(size.height))")
            if let frameRate { parts.append(Self.frameRate(frameRate)) }
            if let videoCodec { parts.append(videoCodec) }
        } else {
            if let audioCodec { parts.append(audioCodec) }
            if let sampleRate { parts.append(Self.sampleRate(sampleRate)) }
            if let channels { parts.append(channels == 1 ? "mono" : channels == 2 ? "stereo" : "\(channels) ch") }
            if let bitRate { parts.append("\(Int((bitRate / 1000).rounded())) kbps") }
        }
        if let duration { parts.append(Self.time(duration)) }
        if let byteCount { parts.append(ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)) }
        return parts.joined(separator: " · ")
    }

    static func frameRate(_ rate: Double) -> String {
        let rounded = (rate * 100).rounded() / 100
        return rounded == rounded.rounded() ? "\(Int(rounded)) fps" : String(format: "%.2f fps", rounded)
    }

    static func sampleRate(_ rate: Double) -> String {
        let khz = rate / 1000
        return khz == khz.rounded() ? "\(Int(khz)) kHz" : String(format: "%.1f kHz", khz)
    }

    /// `m:ss`, or `h:mm:ss` from an hour up.
    public static func time(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds.rounded(.down) : 0))
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// An audio file's loudness over time, for the player's waveform: `buckets`
/// peaks in 0...1, each the loudest sample of its slice of the file. It
/// decodes to mono 8 kHz floats (enough for a picture) and stops early when
/// its task is cancelled.
public enum AudioWaveform {
    public static func peaks(url: URL, buckets: Int) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, buckets > 0 else { return [] }
        let sampleRate = 8000.0
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }

        let perBucket = max(1, Int(duration * sampleRate / Double(buckets)))
        var peaks = [Float](repeating: 0, count: buckets)
        var sampleIndex = 0
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let count = length / MemoryLayout<Float>.size
            if samples.count < count { samples = [Float](repeating: 0, count: count) }
            // The block may be in pieces: copy it out whole.
            guard samples.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: $0.baseAddress!) }) == noErr else { continue }
            for i in 0..<count {
                let bucket = min(sampleIndex / perBucket, buckets - 1)
                let value = abs(samples[i])
                if value > peaks[bucket] { peaks[bucket] = value }
                sampleIndex += 1
            }
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        // Scale so the loudest bar fills the height; silence stays flat.
        let loudest = peaks.max() ?? 0
        return loudest > 0 ? peaks.map { min(1, $0 / loudest) } : peaks
    }
}
