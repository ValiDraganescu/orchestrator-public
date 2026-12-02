import AVFoundation
import XCTest
@testable import OrchestratorCore

final class MediaDetailsTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("MediaDetailsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// One second of a loud tone, then one second of silence, mono 44.1 kHz.
    private func toneThenSilence() throws -> URL {
        let url = folder.appendingPathComponent("tone.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        ])
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200)!
        buffer.frameLength = 88_200
        let samples = buffer.floatChannelData![0]
        for i in 0..<88_200 {
            samples[i] = i < 44_100 ? 0.8 * sin(Float(i) * 2 * .pi * 440 / 44_100) : 0
        }
        try file.write(from: buffer)
        return url
    }

    func testDetailsOfAWav() async throws {
        let details = await MediaDetails.load(url: try toneThenSilence())
        XCTAssertEqual(details.audioCodec, "PCM")
        XCTAssertEqual(details.sampleRate, 44_100)
        XCTAssertEqual(details.channels, 1)
        XCTAssertEqual(details.duration ?? 0, 2, accuracy: 0.01)
        XCTAssertNil(details.pixelSize)
        XCTAssertTrue(details.summary.hasPrefix("PCM · 44.1 kHz · mono · "), details.summary)
        XCTAssertTrue(details.summary.contains("0:02"), details.summary)
    }

    func testWaveformFollowsLoudness() async throws {
        let peaks = try await AudioWaveform.peaks(url: try toneThenSilence(), buckets: 20)
        XCTAssertEqual(peaks.count, 20)
        XCTAssertGreaterThan(peaks[..<9].min() ?? 0, 0.9, "the tone fills the bars")
        XCTAssertLessThan(peaks[11...].max() ?? 1, 0.01, "silence stays flat")
    }

    func testFormatting() {
        XCTAssertEqual(MediaDetails.time(62.9), "1:02")
        XCTAssertEqual(MediaDetails.time(3725), "1:02:05")
        XCTAssertEqual(MediaDetails.frameRate(29.97), "29.97 fps")
        XCTAssertEqual(MediaDetails.frameRate(30), "30 fps")
        XCTAssertEqual(MediaDetails.sampleRate(48_000), "48 kHz")
        XCTAssertEqual(MediaDetails.codecName(kAudioFormatMPEGLayer3), "MP3")
        XCTAssertEqual(MediaDetails.codecName(kCMVideoCodecType_H264), "H.264")
    }
}
