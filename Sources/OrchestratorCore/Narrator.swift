import AppKit
import AVFoundation
import FluidAudio
import Foundation
import IOKit.hid

/// Per-session narrator backed by a local mlx-audio install (Kokoro by default).
///
/// Shape-compatible with the v1 `AVSpeechSynthesizer`-based narrator: same
/// `speak(_:)` / `stop()` static façade, same "queue utterances, play them
/// serially" contract, same call sites (`Store.setNarrationMode` and the
/// `narrate` control command). The difference is entirely internal — we shell
/// out to `python -m mlx_audio.tts.generate` to synthesise a WAV, then play
/// it via `AVAudioPlayer`.
///
/// Generation runs on a background queue, playback on the main actor. A
/// single serial `OperationQueue` owns the pipeline so `speak("a"); speak("b")`
/// produces two files and plays them in order. `stop()` cancels the queue,
/// terminates any running `python` child, and stops the current player.
///
/// Config knobs live in `UserDefaults` (see `narratorPython`, `narratorModel`,
/// `narratorVoice`). Defaults match the dev setup documented in
/// `docs/narrator-mlx-audio-setup.md`; change them there or via `defaults
/// write` on a machine that's installed mlx-audio somewhere else.
public enum Narrator {
    // MARK: - Config (UserDefaults-overridable)

    private static let defaultPython =
        NSHomeDirectory() + "/git/dev/mlx-audio/.venv/bin/python"
    private static let defaultModel = "mlx-community/Kokoro-82M-bf16"
    private static let defaultVoice = "af_heart"

    private static var pythonPath: String {
        UserDefaults.standard.string(forKey: "narratorPython") ?? defaultPython
    }
    private static var modelID: String {
        UserDefaults.standard.string(forKey: "narratorModel") ?? defaultModel
    }
    private static var voiceID: String {
        UserDefaults.standard.string(forKey: "narratorVoice") ?? defaultVoice
    }

    /// The venv python the fallback subprocess runs, as configured; the
    /// doctor checks it exists.
    public static var configuredPythonPath: String { pythonPath }
    /// The mlx-audio model id the fallback loads, as configured.
    public static var configuredModel: String { modelID }

    /// Playback volume in 0.0–1.0, passed to `AVAudioPlayer.volume`. Gates
    /// the peak-normalised audio; the WAV itself is already scaled to −1 dB
    /// FS so full volume == system-level loudness.
    public static var volume: Float {
        get {
            if UserDefaults.standard.object(forKey: "narratorVolume") == nil { return 1.0 }
            let v = UserDefaults.standard.float(forKey: "narratorVolume")
            return max(0.0, min(1.0, v))
        }
        set {
            UserDefaults.standard.set(max(0.0, min(1.0, newValue)), forKey: "narratorVolume")
        }
    }

    /// When true, tap the system Play/Pause media key once before narration
    /// and once after, so YouTube / Spotify / Music / most podcast apps
    /// pause for the duration of the clip and resume automatically. Off by
    /// default; users opt in via Settings. `OtherAudioPauser` skips the tap
    /// unless a known media player has audio output running, so it never
    /// launches Music into silence.
    public static var pauseOtherAudio: Bool {
        get { UserDefaults.standard.bool(forKey: "narratorPauseOtherAudio") }
        set { UserDefaults.standard.set(newValue, forKey: "narratorPauseOtherAudio") }
    }

    // MARK: - Synthesis without playback

    /// Synthesize `text` to a 24 kHz mono 16-bit PCM WAV via the embedded
    /// Kokoro chain — no playback, no queue. Used for the phone alarm
    /// ringtone (the reminder is spoken by the iPhone at fire time).
    /// Throws when the embedded engine is unavailable; there is no venv
    /// fallback here (the caller degrades to a default alarm sound).
    public static func synthesizeWav(_ text: String) async throws -> Data {
        guard isEmbeddedUsable() else { throw SynthesisError.embeddedUnavailable }
        try await kokoro.initialize()
        return try await kokoro.synthesize(text: text, voice: voiceID)
    }

    private static func isEmbeddedUsable() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return embeddedUsable
    }

    public enum SynthesisError: Error, CustomStringConvertible {
        case embeddedUnavailable
        public var description: String { "embedded Kokoro synthesis is unavailable in this run" }
    }

    // MARK: - State

    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.orchestrator.narrator"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()

    /// Currently-running op, if any. Protected by `lock`. `SpeakOperation`
    /// updates this via `setCurrent` / `clearCurrent`; `stop()` reads it to
    /// reach the live process / player.
    fileprivate static var current: SpeakOperation?
    fileprivate static let lock = NSLock()

    /// Embedded Kokoro engine (FluidAudio's 7-stage ANE CoreML chain) —
    /// the primary synthesis path since the "bake TTS into the app" work.
    /// Same Kokoro-82M model + `af_heart` default voice the mlx-audio venv
    /// used, so narration sounds identical; model weights download once
    /// into `~/Library/Application Support/FluidAudio/Models/` on first
    /// narration (logged, non-fatal). The venv subprocess remains as the
    /// fallback when embedded synthesis fails (e.g. no network on the
    /// very first narration, or a broken model cache).
    ///
    /// The actor is create-once; `initialize()` is loadIfNeeded-cheap
    /// after the first call, so `SpeakOperation` calls it per utterance.
    fileprivate static let kokoro = KokoroAneManager()

    /// Downloads (once) and loads the embedded voice model: the welcome
    /// tour's Download button. The first narration does the same by itself.
    public static func prepareEmbeddedVoice() async throws {
        try await kokoro.initialize()
    }

    /// Flips false after an embedded-synthesis failure so subsequent
    /// utterances in this app run skip straight to the venv fallback
    /// instead of re-paying a doomed model-load attempt per clip.
    /// Guarded by `lock`.
    fileprivate static var embeddedUsable = true

    /// Pause-other-audio batching lives in `OtherAudioPauser` (shared with
    /// dictation). `entered` from `enterPlaybackBatch` must be handed back
    /// to `exitPlaybackBatch` so aborted ops don't mismatch the counter.
    fileprivate static func enterPlaybackBatch() -> Bool {
        OtherAudioPauser.enter(enabled: pauseOtherAudio, reason: "narration")
    }

    fileprivate static func exitPlaybackBatch(entered: Bool) {
        OtherAudioPauser.exit(entered: entered, reason: "narration")
    }

    // MARK: - Public API

    /// Queue a single utterance. Empty / whitespace-only input is dropped
    /// (FR-4: empty summaries are not spoken).
    public static func speak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, FeatureSettings.isOn(.narration) else { return }
        let py = pythonPath, m = modelID, v = voiceID
        Log.info("Narrator.speak: chars=\(trimmed.count) model=\(m) voice=\(v) python=\(py) text=\(Self.logPreview(trimmed))")
        let op = SpeakOperation(
            text: trimmed,
            python: py,
            model: m,
            voice: v
        )
        queue.addOperation(op)
    }

    /// Compact preview helper for log lines. Callers in `ControlServer` use
    /// this too so the format matches across the pipeline.
    public static func logPreview(_ s: String, limit: Int = 400) -> String {
        let collapsed = s.replacingOccurrences(of: "\n", with: " ⏎ ")
        if collapsed.count <= limit { return collapsed }
        return String(collapsed.prefix(limit)) + "…"
    }

    /// Stop any in-flight narration within one runloop tick (FR-8). Cancels
    /// the serial queue (drops pending ops), SIGTERMs the running python
    /// child if we're mid-generation, and stops the AVAudioPlayer if we're
    /// mid-playback.
    public static func stop() {
        queue.cancelAllOperations()
        lock.lock()
        let op = current
        lock.unlock()
        op?.abort()
    }
}

// MARK: - SpeakOperation

/// One narration: synthesise → play → finish. Generation runs synchronously
/// inside `main()` (we're on the serial queue's worker thread, so blocking
/// is fine). Playback hops to the main thread because AVAudioPlayer wants a
/// run loop; we block the worker on a DispatchSemaphore until playback ends
/// so the next `SpeakOperation` doesn't start early.
fileprivate final class SpeakOperation: Operation, @unchecked Sendable {
    public let text: String
    public let python: String
    public let model: String
    public let voice: String

    private var process: Process?
    private var player: AVAudioPlayer?
    private var tempDir: URL?
    private let playbackDone = DispatchSemaphore(value: 0)

    public init(text: String, python: String, model: String, voice: String) {
        self.text = text
        self.python = python
        self.model = model
        self.voice = voice
    }

    override func main() {
        defer { cleanupTempDir() }
        guard !isCancelled else { return }

        Narrator.lock.lock()
        Narrator.current = self
        Narrator.lock.unlock()
        defer {
            Narrator.lock.lock()
            if Narrator.current === self { Narrator.current = nil }
            Narrator.lock.unlock()
        }

        // Embedded Kokoro first; venv subprocess only as fallback.
        let wavURL = generateEmbeddedWav() ?? generateWav()
        guard let wav = wavURL, !isCancelled else { return }

        // Kokoro outputs conservatively-normalised 16-bit PCM; at unity
        // gain it lands well below Spotify/YouTube perceived loudness.
        // Peak-normalise in place before playback so the narration matches
        // system volume without the user cranking the slider.
        normaliseWavInPlace(url: wav)

        // If the user opted into pause-other-audio, tap Play/Pause once
        // before this clip starts. A batch counter in Narrator ensures
        // consecutive clips don't toggle the key per-clip — we only tap
        // on the 0→1 and 1→0 transitions of the batch.
        let enteredBatch = Narrator.enterPlaybackBatch()

        let playbackVolume = Narrator.volume
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isCancelled else {
                self?.playbackDone.signal()
                return
            }
            do {
                let p = try AVAudioPlayer(contentsOf: wav)
                p.volume = playbackVolume
                p.isMeteringEnabled = true
                p.delegate = NarratorDelegate.shared
                NarratorDelegate.shared.register(player: p) { [weak self] in
                    // Delegate callbacks arrive on the main thread.
                    MainActor.assumeIsolated { NarratorActivity.shared.detach(p) }
                    self?.playbackDone.signal()
                }
                self.player = p
                if p.play() {
                    MainActor.assumeIsolated { NarratorActivity.shared.attach(p) }
                } else {
                    NarratorDelegate.shared.unregister(player: p)
                    self.playbackDone.signal()
                }
            } catch {
                Log.info("Narrator: AVAudioPlayer init failed: \(error)")
                self.playbackDone.signal()
            }
        }

        playbackDone.wait()
        // Batch exit happens on the worker thread after playback finishes
        // (or after an abort signal unblocks the semaphore). Either way we
        // owe the counter a decrement so the 1→0 transition fires the
        // resume tap at the end of the batch.
        Narrator.exitPlaybackBatch(entered: enteredBatch)
    }

    /// Synthesize via the in-process Kokoro ANE chain. Returns the WAV URL
    /// or nil on any failure (caller falls back to the venv subprocess).
    /// Blocks the serial queue's worker thread on a semaphore — same
    /// contract as the subprocess path (utterances play strictly in order).
    private func generateEmbeddedWav() -> URL? {
        Narrator.lock.lock()
        let usable = Narrator.embeddedUsable
        Narrator.lock.unlock()
        guard usable, !isCancelled else { return nil }

        let text = self.text
        let voice = self.voice
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var wavData: Data?
        nonisolated(unsafe) var failure: String?
        let startedAt = Date()
        Task.detached(priority: .userInitiated) {
            do {
                try await Narrator.kokoro.initialize()
                wavData = try await Narrator.kokoro.synthesize(text: text, voice: voice)
            } catch {
                failure = "\(error)"
            }
            sem.signal()
        }
        sem.wait()
        let elapsed = Date().timeIntervalSince(startedAt)

        if let failure {
            Log.info("Narrator: embedded Kokoro failed after \(String(format: "%.2f", elapsed))s — falling back to venv. \(Narrator.logPreview(failure))")
            Narrator.lock.lock()
            Narrator.embeddedUsable = false
            Narrator.lock.unlock()
            return nil
        }
        guard let wavData else { return nil }

        let dir: URL
        do {
            dir = try FileManager.default.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: URL(fileURLWithPath: NSTemporaryDirectory()),
                create: true
            )
        } catch {
            Log.info("Narrator: temp dir creation failed: \(error)")
            return nil
        }
        self.tempDir = dir
        let wav = dir.appendingPathComponent("utt_embedded.wav")
        do {
            try wavData.write(to: wav)
        } catch {
            Log.info("Narrator: embedded WAV write failed: \(error)")
            return nil
        }
        Log.info("Narrator: embedded synthesis ok elapsed=\(String(format: "%.2f", elapsed))s bytes=\(wavData.count)")
        return wav
    }

    /// Run `python -m mlx_audio.tts.generate ...`, return the resulting WAV
    /// URL or nil on failure / cancel. Fallback path — see
    /// `generateEmbeddedWav()`.
    private func generateWav() -> URL? {
        let dir: URL
        do {
            dir = try FileManager.default.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: URL(fileURLWithPath: NSTemporaryDirectory()),
                create: true
            )
        } catch {
            Log.info("Narrator: temp dir creation failed: \(error)")
            return nil
        }
        self.tempDir = dir

        let prefix = "utt"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: python)
        proc.arguments = [
            "-m", "mlx_audio.tts.generate",
            "--model", model,
            "--text", text,
            "--voice", voice,
            "--output_path", dir.path,
            "--file_prefix", prefix,
            "--audio_format", "wav",
        ]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        self.process = proc

        let startedAt = Date()
        do {
            try proc.run()
        } catch {
            Log.info("Narrator: failed to launch \(python): \(error)")
            return nil
        }
        proc.waitUntilExit()
        self.process = nil
        let elapsed = Date().timeIntervalSince(startedAt)

        guard proc.terminationStatus == 0 else {
            if !isCancelled {
                let errBytes = (try? errPipe.fileHandleForReading.readToEnd() ?? Data()) ?? Data()
                let errStr = String(data: errBytes, encoding: .utf8) ?? ""
                Log.info("Narrator: mlx-audio exited \(proc.terminationStatus) after \(String(format: "%.2f", elapsed))s stderr=\(Narrator.logPreview(errStr))")
            }
            return nil
        }

        let wav = dir.appendingPathComponent("\(prefix)_000.wav")
        guard FileManager.default.fileExists(atPath: wav.path) else {
            Log.info("Narrator: expected output missing at \(wav.path)")
            return nil
        }
        Log.info("Narrator: synthesis ok elapsed=\(String(format: "%.2f", elapsed))s wav=\(wav.lastPathComponent)")
        return wav
    }

    /// Peak-normalise a 16-bit PCM WAV in place so the output plays at
    /// perceived-similar loudness to other macOS apps (Music, Spotify,
    /// YouTube). Kokoro's raw output sits ~12 dB below full scale which
    /// reads as "quiet" next to commercial media. We scan the `data` chunk
    /// for peak magnitude and scale every sample so the peak reaches
    /// −1 dB FS (leaves headroom for codec rounding).
    ///
    /// Fast path: if the WAV isn't 16-bit PCM (the only format Kokoro
    /// emits), or if parsing fails, we bail silently — unprocessed audio
    /// still plays, just at the original lower volume.
    private func normaliseWavInPlace(url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        guard let (out, peak, gain) = WavNormaliser.normalised(data) else { return }
        do {
            try out.write(to: url)
            Log.info("Narrator: normalised peak=\(peak) → \(WavNormaliser.target) gain=\(String(format: "%.2f", gain))×")
        } catch {
            Log.info("Narrator: normalise write failed: \(error)")
        }
    }

    /// Called from `Narrator.stop()`. Cancels the op, kills the generator
    /// if running, stops the player if playing. Safe to call from any
    /// thread.
    public func abort() {
        cancel()
        if let p = process, p.isRunning {
            p.terminate()
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let p = self.player else { return }
            if p.isPlaying { p.stop() }
            NarratorDelegate.shared.unregister(player: p)
            MainActor.assumeIsolated { NarratorActivity.shared.detach(p) }
        }
        playbackDone.signal()
    }

    private func cleanupTempDir() {
        if let dir = tempDir {
            try? FileManager.default.removeItem(at: dir)
        }
    }
}

// MARK: - AVAudioPlayer delegate trampoline

/// `AVAudioPlayer.delegate` is weak, so we can't hand ownership to the op
/// directly. Single shared delegate maps player → completion closure.
private final class NarratorDelegate: NSObject, AVAudioPlayerDelegate {
    public static let shared = NarratorDelegate()

    private var completions: [ObjectIdentifier: () -> Void] = [:]
    private let lock = NSLock()

    public func register(player: AVAudioPlayer, completion: @escaping () -> Void) {
        lock.lock()
        completions[ObjectIdentifier(player)] = completion
        lock.unlock()
    }

    public func unregister(player: AVAudioPlayer) {
        lock.lock()
        completions.removeValue(forKey: ObjectIdentifier(player))
        lock.unlock()
    }

    public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully _: Bool) {
        fire(player)
    }

    public func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error _: Error?) {
        fire(player)
    }

    private func fire(_ player: AVAudioPlayer) {
        lock.lock()
        let completion = completions.removeValue(forKey: ObjectIdentifier(player))
        lock.unlock()
        completion?()
    }
}

// MARK: - MediaKey

/// Minimal posted-event helper to simulate a Play/Pause media key press.
/// Used by the narrator to duck other apps' audio around each narration
/// (YouTube / Spotify / Music / podcast apps all listen for this key and
/// pause). The round-trip is two taps: one before narration starts, one
/// after it ends — the second tap resumes whatever was playing.
///
/// This is the `NSSystemDefined` / `NSSystemDefinedAuxControlButtonsSubtype`
/// recipe that has been the supported way to post media keys since
/// ~macOS 10.6; newer CGEvent-only approaches don't reach browser media
/// session handlers, which is what we actually need for YouTube.
public enum MediaKey {
    /// The IOKit key code for Play/Pause. Declared here rather than
    /// importing `IOKit/hidsystem/ev_keymap.h` because Swift can't see
    /// the `NX_KEYTYPE_PLAY` macro directly.
    private static let playPauseKeyCode: Int32 = 16  // NX_KEYTYPE_PLAY

    public static func pressPlayPause() {
        postKey(keyCode: playPauseKeyCode, isDown: true)
        postKey(keyCode: playPauseKeyCode, isDown: false)
    }

    /// Post an NSSystemDefined event with the aux-button subtype macOS uses
    /// for media keys. `data1` packs (keyCode << 16) | (state << 8); state
    /// is 0xA for key-down, 0xB for key-up. `data2` is unused (−1).
    private static func postKey(keyCode: Int32, isDown: Bool) {
        let state: Int32 = isDown ? 0xA : 0xB
        let data1 = Int((keyCode << 16) | (state << 8))
        // NSEvent.otherEvent is nominally main-thread, but posting a
        // system-defined event works fine off-main in practice; we still
        // hop for safety because AppKit is strict in debug builds.
        let post: () -> Void = {
            guard let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: 0xA00),
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,          // NSSystemDefinedAuxControlButtonsSubtype
                data1: data1,
                data2: -1
            ), let cg = event.cgEvent else { return }
            cg.post(tap: .cghidEventTap)
        }
        if Thread.isMainThread {
            post()
        } else {
            DispatchQueue.main.sync(execute: post)
        }
    }
}

// MARK: - WAV peak normaliser

/// Peak-normalises 16-bit PCM WAV bytes to −1 dB FS. Shared by narration
/// playback and the phone-alarm ringtone (the phone plays the bytes as-is,
/// so they must already be at full loudness).
public enum WavNormaliser {
    /// −1 dB FS ≈ 29204 of Int16's 32767.
    public static let target: Int32 = 29204

    /// Returns the normalised bytes plus (peak, gain), or nil when the WAV
    /// isn't 16-bit PCM, is malformed, is silent, or is already near the
    /// target (nothing to do — callers keep the original).
    public static func normalised(_ input: Data) -> (Data, Int32, Double)? {
        var data = input
        guard data.count >= 44,
              data.subdata(in: 0..<4) == Data("RIFF".utf8),
              data.subdata(in: 8..<12) == Data("WAVE".utf8) else { return nil }

        // Walk chunks to find `fmt ` and `data`. Chunk headers: 4-byte id,
        // 4-byte LE size, payload. Start at offset 12 (after RIFF header).
        var offset = 12
        var fmtRange: Range<Int>? = nil
        var dataRange: Range<Int>? = nil
        while offset + 8 <= data.count {
            let id = data.subdata(in: offset..<offset+4)
            let size = data.withUnsafeBytes { raw -> Int in
                let p = raw.baseAddress!.advanced(by: offset + 4).assumingMemoryBound(to: UInt32.self)
                return Int(UInt32(littleEndian: p.pointee))
            }
            let payloadStart = offset + 8
            let payloadEnd = payloadStart + size
            guard payloadEnd <= data.count else { break }
            if id == Data("fmt ".utf8) { fmtRange = payloadStart..<payloadEnd }
            else if id == Data("data".utf8) { dataRange = payloadStart..<payloadEnd }
            offset = payloadEnd + (size & 1)
        }
        guard let fmtRange, let dataRange, fmtRange.count >= 16 else { return nil }

        let format: UInt16 = data.withUnsafeBytes { raw in
            raw.baseAddress!.advanced(by: fmtRange.lowerBound).assumingMemoryBound(to: UInt16.self).pointee
        }
        let bitsPerSample: UInt16 = data.withUnsafeBytes { raw in
            raw.baseAddress!.advanced(by: fmtRange.lowerBound + 14).assumingMemoryBound(to: UInt16.self).pointee
        }
        guard format == 1, bitsPerSample == 16 else { return nil }

        let sampleCount = dataRange.count / 2
        guard sampleCount > 0 else { return nil }

        var peak: Int32 = 0
        data.withUnsafeBytes { raw in
            let base = raw.baseAddress!.advanced(by: dataRange.lowerBound).assumingMemoryBound(to: Int16.self)
            for i in 0..<sampleCount {
                let v = Int32(base[i])
                let mag = v < 0 ? -v : v
                if mag > peak { peak = mag }
            }
        }
        guard peak > 0, peak < target - 300 else { return nil }
        let gain = Double(target) / Double(peak)

        data.withUnsafeMutableBytes { raw in
            let base = raw.baseAddress!.advanced(by: dataRange.lowerBound).assumingMemoryBound(to: Int16.self)
            for i in 0..<sampleCount {
                let scaled = Double(base[i]) * gain
                base[i] = Int16(max(-32768.0, min(32767.0, scaled)))
            }
        }
        return (data, peak, gain)
    }
}
