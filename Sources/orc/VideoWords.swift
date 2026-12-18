import FluidAudio
import Foundation

/// `orc video words AUDIO --out JSON`: the words said in an audio file with
/// their times, by Parakeet TDT v2 on the Neural Engine (the model dictation
/// uses, downloaded once into FluidAudio's shared models folder). The video
/// agent's `tools/index` calls it through `lib.words`. Writes
/// `{"text": …, "wordTimings": [{"word", "startTime", "endTime"}]}`.
enum VideoWords {
    static func run(_ rest: [String]) -> Never {
        var audio: String?
        var out: String?
        var i = 0
        while i < rest.count {
            switch rest[i] {
            case "--out":
                i += 1
                guard i < rest.count else { die("--out needs a file") }
                out = (rest[i] as NSString).expandingTildeInPath
            default:
                audio = (rest[i] as NSString).expandingTildeInPath
            }
            i += 1
        }
        guard let audio, let out else { die("usage: orc video words AUDIO --out WORDS.json") }
        guard FileManager.default.fileExists(atPath: audio) else { die("\(audio) does not exist") }

        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var failure: Error?
        Task {
            do {
                let models = try await AsrModels.downloadAndLoad(version: .v2)
                let manager = AsrManager(models: models)
                var state = try TdtDecoderState()
                let result = try await manager.transcribe(URL(fileURLWithPath: audio), decoderState: &state)
                let words = buildWordTimings(from: result.tokenTimings ?? []).map {
                    ["word": $0.word, "startTime": $0.startTime, "endTime": $0.endTime] as [String: Any]
                }
                let json = try JSONSerialization.data(withJSONObject: ["text": result.text, "wordTimings": words] as [String: Any])
                try json.write(to: URL(fileURLWithPath: out))
                await manager.cleanup()
            } catch {
                failure = error
            }
            done.signal()
        }
        done.wait()
        if let failure { die("transcribing \(audio) failed: \(failure.localizedDescription)") }
        print(out)
        exit(0)
    }
}
