import AVFoundation
import MediaToolbox

/// The latest few thousand samples the app's player sent to the speakers,
/// mixed to mono, for the visualizer (`AudioVisualizer`). Written by the
/// tap on CoreAudio's realtime thread, read on main by the visualizer.
///
/// Realtime rules: the tap never allocates, never waits (it `try`s the lock
/// and drops a buffer it can't take) and touches no main-actor state.
final class AudioSampleRing: @unchecked Sendable {
    static let shared = AudioSampleRing()

    static let capacity = 4096
    private let lock = NSLock()
    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: AudioSampleRing.capacity)
    private var head = 0
    /// Grows with every buffer written; the reader tells new sound from a
    /// pause by it.
    private var written: UInt64 = 0
    private var format = AudioStreamBasicDescription()

    private init() {
        samples.initialize(repeating: 0, count: Self.capacity)
    }

    var sampleRate: Double {
        lock.lock(); defer { lock.unlock() }
        return format.mSampleRate > 0 ? format.mSampleRate : 44_100
    }

    func prepare(_ format: AudioStreamBasicDescription) {
        lock.lock(); defer { lock.unlock() }
        self.format = format
    }

    /// The tap's buffers, float PCM only (what AVPlayer hands a tap).
    func write(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
        guard frames > 0, lock.try() else { return }
        defer { lock.unlock() }
        guard format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { return }
        let nonInterleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let channels = max(Int(format.mChannelsPerFrame), 1)
        for frame in 0..<frames {
            var sum: Float = 0
            if nonInterleaved {
                for buffer in buffers {
                    guard let data = buffer.mData?.assumingMemoryBound(to: Float.self),
                          Int(buffer.mDataByteSize) / MemoryLayout<Float>.size > frame else { continue }
                    sum += data[frame]
                }
                sum /= Float(max(buffers.count, 1))
            } else if let buffer = buffers.first, let data = buffer.mData?.assumingMemoryBound(to: Float.self),
                      Int(buffer.mDataByteSize) / MemoryLayout<Float>.size >= (frame + 1) * channels {
                for channel in 0..<channels { sum += data[frame * channels + channel] }
                sum /= Float(channels)
            }
            samples[head] = sum
            head = (head + 1) % Self.capacity
        }
        written &+= 1
    }

    /// Copies the newest `out.count` samples, oldest first. Returns the
    /// write count, to compare with the previous read's.
    func read(into out: inout [Float]) -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        let count = min(out.count, Self.capacity)
        var index = (head - count + Self.capacity) % Self.capacity
        for i in 0..<count {
            out[i] = samples[index]
            index = (index + 1) % Self.capacity
        }
        return written
    }
}

/// Puts a processing tap on an item's audio track that feeds
/// `AudioSampleRing.shared`. Only the app's player (`AudioNowPlaying`) uses
/// it. The track loads asynchronously; the mix is set when it has.
enum AudioSampleTap {
    @MainActor
    static func attach(to item: AVPlayerItem) {
        let asset = item.asset
        Task { @MainActor in
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
                  let tap = makeTap() else { return }
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.audioTapProcessor = tap
            let mix = AVMutableAudioMix()
            mix.inputParameters = [parameters]
            item.audioMix = mix
        }
    }

    private static func makeTap() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: nil,
            init: nil,
            finalize: nil,
            prepare: { _, _, format in
                AudioSampleRing.shared.prepare(format.pointee)
            },
            unprepare: nil,
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr else { return }
                AudioSampleRing.shared.write(UnsafeMutableAudioBufferListPointer(bufferList), frames: Int(framesOut.pointee))
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr else { return nil }
        return tap
    }
}
