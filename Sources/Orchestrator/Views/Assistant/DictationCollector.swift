import AppKit
import OrchestratorCore

/// One dictation session's transcript and its screenshots. "Screenshot
/// two" (or ⇧⌥2, placed by when it was pressed) captures monitor 2 — the same grammar, monitor numbers (Notes →
/// Monitors) and early capture as a note session (`SpokenScreenshots`) —
/// into `~/Pictures/<AppName>/Dictation/`, and the delivered text carries
/// the picture's path where the command was said (`DictationTranscript`).
@MainActor
final class DictationCollector {
    private(set) var transcript = DictationTranscript()
    /// Why spoken screenshots could not be taken, in order.
    private(set) var failures: [String] = []
    private let shots: SpokenScreenshots

    init() {
        let folder = DictationTranscript.screenshotFolder()
        let reserved = ReservedNames()
        shots = SpokenScreenshots(logTag: "Dictation") { monitor, date in
            let name = DictationTranscript.screenshotFileName(monitor: monitor, at: date) { name in
                reserved.names.contains(name)
                    || FileManager.default.fileExists(atPath: (folder as NSString).appendingPathComponent(name))
            }
            reserved.names.insert(name)
            return URL(fileURLWithPath: folder).appendingPathComponent(name)
        }
    }

    /// Live text of utterance `segment`: captures start as soon as a
    /// command is unambiguous.
    func partial(_ text: String, segment: Int) {
        shots.partial(text, segment: segment)
    }

    /// ⇧⌥<n>: capture now; `add` places it.
    func screenshotKey(monitor: Int?, id: Int) {
        shots.keyPressed(monitor: monitor, id: id)
    }

    /// One finished utterance, raw (cleanup runs on the prose at the end),
    /// with its ⇧⌥<n> screenshots in place.
    func add(_ chunks: [UtteranceChunk], segment: Int) async {
        defer { shots.settle(segment: segment) }
        for chunk in chunks {
            switch chunk {
            case .text(let text):
                await add(text, segment: segment)
            case .keyedScreenshot(let id):
                record(await shots.keyedShot(id: id), sound: false)
            }
        }
    }

    /// Prose with no screenshot command is kept exactly as heard.
    private func add(_ text: String, segment: Int) async {
        let parts = NoteVoiceCommands.parse(text, paragraphs: false)
        guard parts.contains(where: { if case .screenshot = $0 { return true } else { return false } }) else {
            transcript.append(prose: text)
            return
        }
        for part in parts {
            switch part {
            case .text(let prose):
                transcript.append(prose: prose)
            case .paragraphBreak:
                break // not parsed for dictation
            case .screenshot(let monitor):
                record(await shots.shot(monitor: monitor, segment: segment), sound: true)
            }
        }
    }

    private func record(_ result: Result<SpokenScreenshots.Shot, NoteCaptureError>, sound: Bool) {
        switch result {
        case .success(let shot):
            transcript.append(screenshot: shot.url.path, label: shot.label)
            if sound { SpokenScreenshots.playShutter() }
        case .failure(let error):
            failures.append(error.message)
            Log.info("Dictation: screenshot failed: \(error.message)")
            if sound { NSSound(named: "Basso")?.play() }
        }
    }

    /// The text to deliver: prose cleaned by `clean`, screenshots as paths.
    func finish(clean: (String) async -> String) async -> String {
        shots.settleAll()
        return await transcript.composed(clean: clean)
    }
}

/// File names handed out but maybe not written yet.
private final class ReservedNames {
    var names: Set<String> = []
}
