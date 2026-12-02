import AppKit
import OrchestratorCore

/// Screenshots asked for by voice ("screenshot 2") or by key (⇧⌥2), for
/// one mic session — a note (`NoteTakingController`) or a dictation
/// (`DictationCollector`).
///
/// A key press captures at once (`keyPressed`) and the utterance chunks
/// place it later by its mark id (`keyedShot`).
///
/// Captures fire EARLY: the live transcript is watched for an unambiguous
/// command ("screenshot two", "screenshot 2") and the capture starts right
/// then, not seconds later when the pause ends the utterance — the screen
/// is what the user was looking at when they said it. The final transcript
/// decides: an early capture it confirms is used (`shot`), one it doesn't
/// is deleted (`settle`), and a command only the final text has (the
/// "screenshot to" homophone) is captured at that point.
@MainActor
final class SpokenScreenshots {
    struct Shot {
        let url: URL
        /// The monitor number it was asked for, or the one the pointer's
        /// display has (nil when that display has no number).
        let monitor: Int?
        let displayName: String
        let takenAt: Date

        var label: String { monitor.map { "Monitor \($0)" } ?? "Screenshot" }
    }

    /// A free file URL for a capture of `monitor` taken at a date.
    typealias Destination = (_ monitor: Int?, _ at: Date) -> URL

    private struct EarlyShot {
        let monitor: Int
        /// Word index of the command in the live transcript.
        let word: Int
        let task: Task<Result<Shot, NoteCaptureError>, Never>
        var consumed = false
    }

    private let logTag: String
    private let destination: Destination
    private let monitors = MonitorAssignments.shared
    /// Captures started from the live transcript, per utterance.
    private var early: [Int: [EarlyShot]] = [:]
    /// Captures started by ⇧⌥<n>, by mark id.
    private var keyed: [Int: Task<Result<Shot, NoteCaptureError>, Never>] = [:]

    init(logTag: String, destination: @escaping Destination) {
        self.logTag = logTag
        self.destination = destination
    }

    /// The live transcript of utterance `segment`: start a capture for
    /// every command it has that hasn't one yet. Captures are sticky: a
    /// later partial that no longer reads as a command ("screenshot to" →
    /// "screenshot to the comment") keeps it — the final transcript decides.
    func partial(_ text: String, segment: Int) {
        var shots = early[segment] ?? []
        var started = false
        for command in NoteVoiceCommands.screenshotCommands(inPartial: text) {
            // Revisions shift words a little; the same monitor near the
            // same word is the same command.
            if shots.contains(where: { $0.monitor == command.monitor && abs($0.word - command.word) <= Self.wordSlack }) { continue }
            let monitor = command.monitor
            Log.info("\(logTag): early capture of monitor \(monitor) from \"\(text)\"")
            shots.append(EarlyShot(monitor: monitor, word: command.word, task: Task { await self.capture(monitor: monitor) }))
            started = true
        }
        if started { early[segment] = shots }
    }

    private static let wordSlack = 2

    /// The capture for one command of the final transcript: the early one
    /// the live transcript already started, or a fresh one.
    func shot(monitor: Int?, segment: Int) async -> Result<Shot, NoteCaptureError> {
        if let monitor, var shots = early[segment],
           let i = shots.firstIndex(where: { !$0.consumed && $0.monitor == monitor }) {
            shots[i].consumed = true
            early[segment] = shots
            return await shots[i].task.value
        }
        return await capture(monitor: monitor)
    }

    /// ⇧⌥<n> was pressed: capture `monitor` (nil = the display under the
    /// pointer) now, with the shutter (or Basso) as soon as it is taken —
    /// the user hears it while still talking.
    func keyPressed(monitor: Int?, id: Int) {
        Log.info("\(logTag): key capture of \(monitor.map { "monitor \($0)" } ?? "the pointer's display")")
        keyed[id] = Task {
            let result = await self.capture(monitor: monitor)
            switch result {
            case .success: Self.playShutter()
            case .failure: NSSound(named: "Basso")?.play()
            }
            return result
        }
    }

    /// The capture of key press `id` (the sound already played).
    func keyedShot(id: Int) async -> Result<Shot, NoteCaptureError> {
        guard let task = keyed.removeValue(forKey: id) else {
            return .failure(NoteCaptureError("The screenshot was lost."))
        }
        return await task.value
    }

    /// Utterance `segment` is final: delete the early captures it didn't
    /// confirm.
    func settle(segment: Int) {
        guard let shots = early.removeValue(forKey: segment) else { return }
        for shot in shots where !shot.consumed {
            let tag = logTag
            Task {
                if case .success(let s) = await shot.task.value {
                    try? FileManager.default.removeItem(at: s.url)
                    Log.info("\(tag): dropped unconfirmed early capture \(s.url.lastPathComponent)")
                }
            }
        }
    }

    /// The session is over.
    func settleAll() {
        for segment in Array(early.keys) { settle(segment: segment) }
    }

    private func capture(monitor: Int?) async -> Result<Shot, NoteCaptureError> {
        let display: DisplayInfo
        if let monitor {
            switch monitors.resolve(monitor: monitor) {
            case .success(let d): display = d
            case .failure(let error): return .failure(error)
            }
        } else if let d = monitors.displayUnderPointer() {
            display = d
        } else {
            return .failure(NoteCaptureError("No display is connected."))
        }
        let now = Date()
        let number = monitor ?? monitors.monitorNumber(of: display)
        let url = destination(number, now)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await ScreenshotCapturer.capture(display, to: url, excluding: VoiceHUD.shared.windowIDs)
        } catch {
            return .failure(error as? NoteCaptureError ?? NoteCaptureError(error.localizedDescription))
        }
        return .success(Shot(url: url, monitor: number, displayName: display.name, takenAt: now))
    }

    private static let soundsDir = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/"

    static func playShutter() {
        (NSSound(contentsOfFile: soundsDir + "Screen Capture.aif", byReference: true) ?? NSSound(named: "Tink"))?.play()
    }
}
