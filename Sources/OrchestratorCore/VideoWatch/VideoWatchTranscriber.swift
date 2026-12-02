import FluidAudio
import Foundation

/// Speech → `.srt` with the Parakeet models the app already uses for
/// dictation (FluidAudio, on the Neural Engine). crv reads the result as the
/// video's own subtitles, so it never needs Whisper.
///
/// Model per language: English → TDT 0.6B **v2** (English-best, and already
/// downloaded by the dictation tool); Japanese → the TDT ja model; `auto` and
/// the other European languages Parakeet covers → the multilingual **v3**
/// (language hint passed through). Anything else (Chinese, Korean, Arabic, …)
/// has no local model → `model(for:)` is nil and the caller falls back to the
/// platform's auto-captions, or no transcript. Weights download once into
/// FluidAudio's shared models folder.
enum VideoWatchTranscriber {
    struct Cue: Equatable {
        var start: TimeInterval
        var end: TimeInterval
        var text: String
    }

    static func model(for language: String) -> AsrModelVersion? {
        switch language {
        case "en": return .v2
        case "ja": return .tdtJa
        case "auto": return .v3
        default: return Language(rawValue: language) != nil ? .v3 : nil
        }
    }

    static func modelName(_ version: AsrModelVersion) -> String {
        switch version {
        case .v2: return "Parakeet TDT 0.6B v2"
        case .v3: return "Parakeet TDT 0.6B v3"
        case .tdtJa: return "Parakeet TDT 0.6B ja"
        default: return "Parakeet"
        }
    }

    /// Transcribes `video` (only the `from`…`to` window when set) into an SRT
    /// at `srt`, timed in source-video seconds. Returns the cue count; 0
    /// writes nothing (silence / music only).
    static func transcribe(video: String, ffmpeg: String, from: Double?, to: Double?,
                           version: AsrModelVersion, language: String,
                           srt: String, workDir: String, log: String) async throws -> Int {
        let wav = (workDir as NSString).appendingPathComponent("speech.wav")
        defer { try? FileManager.default.removeItem(atPath: wav) }
        var args = ["-nostdin", "-hide_banner", "-loglevel", "error", "-y"]
        if let from { args += ["-ss", VideoWatchRequest.number(from)] }
        if let to { args += ["-to", VideoWatchRequest.number(to)] }
        args += ["-i", video, "-map", "0:a:0", "-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", wav]
        let extract = try await LoggedProcess.run(ffmpeg, args, environment: VideoWatchRuntime.environment(extraPath: []),
                                                      log: log, append: true, timeout: 30 * 60)
        guard extract.status == 0, FileManager.default.fileExists(atPath: wav) else {
            throw VideoWatchError.failed("could not extract the audio track:\n\(extract.logTail)")
        }

        Log.info("video-watch: transcribing with \(modelName(version))")
        let models = try await AsrModels.downloadAndLoad(version: version)
        let manager = AsrManager(models: models)
        defer { Task { await manager.cleanup() } }
        var state = try TdtDecoderState()
        let result = try await manager.transcribe(URL(fileURLWithPath: wav), decoderState: &state,
                                                  language: Language(rawValue: language))
        let words = buildWordTimings(from: result.tokenTimings ?? [])
        let cueList = cues(from: words, offset: from ?? 0)
        guard !cueList.isEmpty else { return 0 }
        try renderSRT(cueList).write(toFile: srt, atomically: true, encoding: .utf8)
        return cueList.count
    }

    // MARK: - Cues

    /// Groups words into subtitle-sized cues: a new cue after a pause
    /// (≥ 0.8s), after sentence-ending punctuation once the cue has some
    /// length, or when it would run past ~7s / 110 characters. crv's
    /// timeline places frames inside these spans, so short cues read better.
    static func cues(from words: [WordTiming], offset: TimeInterval) -> [Cue] {
        var out: [Cue] = []
        var current: [WordTiming] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let text = current.map(\.word).joined(separator: " ")
            out.append(Cue(start: first.startTime + offset, end: last.endTime + offset, text: text))
            current = []
        }

        for word in words {
            if let last = current.last, let first = current.first {
                let pause = word.startTime - last.endTime
                let length = current.reduce(0) { $0 + $1.word.count + 1 }
                let sentenceDone = last.word.last.map { ".?!…。？！".contains($0) } ?? false
                if pause >= 0.8
                    || (sentenceDone && word.startTime - first.startTime >= 1.5)
                    || word.endTime - first.startTime > 7
                    || length + word.word.count > 110 {
                    flush()
                }
            }
            current.append(word)
        }
        flush()
        return out
    }

    static func renderSRT(_ cues: [Cue]) -> String {
        cues.enumerated().map { i, cue in
            "\(i + 1)\n\(timestamp(cue.start)) --> \(timestamp(max(cue.end, cue.start + 0.2)))\n\(cue.text)\n"
        }.joined(separator: "\n")
    }

    static func timestamp(_ t: TimeInterval) -> String {
        let ms = Int((max(0, t) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
}
