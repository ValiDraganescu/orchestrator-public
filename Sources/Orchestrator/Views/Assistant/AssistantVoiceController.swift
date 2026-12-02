import AppKit
import AVFoundation
import FluidAudio
import Foundation
import OrchestratorCore
import SwiftUI

/// Speech-to-text engine for the Assistant tab's mic — fully local, in-app.
///
/// Pipeline (tap-to-toggle — only the user ends a session; silence never
/// does):
///   mic (AVAudioEngine input tap)
///     → Parakeet EOU 120M streaming (FluidAudio `StreamingEouAsrManager`,
///       320ms chunks): live partial transcript + end-of-utterance detection
///     → each end of utterance CUTS A SEGMENT (the mic stays open): the
///       segment's audio gets a batch pass with Parakeet TDT 0.6B v2
///       (`AsrManager`) for the polished text (the streaming engine trades
///       WER for latency; the batch pass is <200ms on ANE), in order, while
///       the user keeps talking — so a long session still ends fast
///     → ⇧⌥<n> screenshots (`ScreenshotHotkeys`, registered while
///       listening) capture at the press and are marked by their sample
///       offset in the utterance; the batch pass's word timings place them
///       in its text (`KeyedScreenshotMarks.chunks`)
///     → dictation: each segment is collected (`DictationCollector` — a
///       spoken "screenshot 2" captures monitor 2 and becomes the
///       picture's path); on the user's stop the prose is cleaned and the
///       text delivered (assistant PTY / focused input / ⌘V elsewhere);
///       notes: every segment goes to the `VoiceNotesSink` as it lands.
///
/// Model weights download once from Hugging Face into
/// `~/Library/Application Support/FluidAudio/Models/` (the library's
/// default cache — app-support-resident, survives every reinstall); the
/// runtime is compiled into the app. Download progress surfaces in the
/// voice bar on first use.
///
/// Concurrency: tap callbacks arrive on an audio thread; buffers flow
/// through an `AsyncStream` so a single consumer task feeds the actor-based
/// EOU manager strictly in order. All `@Published` mutations happen on the
/// main actor.
@MainActor
final class AssistantVoiceController: ObservableObject {
    /// App-wide instance: the Assistant screen, the voice bar, the tab-bar
    /// orb, and the Option+Space hotkey all observe the same pipeline.
    static let shared = AssistantVoiceController()

    enum Status: Equatable {
        /// Models not yet loaded; mic tap will trigger preparation.
        case idle
        /// Downloading / compiling / loading the STT models.
        case preparing(detail: String)
        /// Models resident, mic off.
        case ready
        /// Mic on, streaming.
        case listening
        /// Mic just stopped; final batch pass running.
        case finalizing
        /// Short mic-test capture running (record → playback, no STT).
        case testingMic
        /// Something failed (mic permission, model download, …).
        case error(String)
    }

    /// What the open mic session is for.
    enum SessionKind: Equatable {
        /// ⌥Space / the Assistant mic: one transcript, delivered when the
        /// user ends the session.
        case dictation
        /// ⇧⌥Space: every utterance goes to the note as soon as it is
        /// transcribed (`VoiceNotesSink`).
        case notes
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var sessionKind: SessionKind = .dictation
    /// Live partial transcript of the utterance in progress (streaming
    /// engine output; resets at every end of utterance).
    @Published private(set) var partialText: String = ""
    /// Dictation: the utterances already transcribed this session, joined.
    @Published private(set) var committedText: String = ""

    /// Everything heard so far this dictation, for the HUD.
    var liveTranscript: String {
        [committedText, partialText].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// A note-taking session holds the mic (listening, or still
    /// transcribing its last utterance).
    var isTakingNotes: Bool {
        guard sessionKind == .notes else { return false }
        switch status {
        case .listening, .finalizing, .preparing: return true
        default: return false
        }
    }
    /// Rolling per-buffer input levels (RMS, 0…1) while listening — the
    /// voice bar renders these as a live waveform so "is my voice
    /// reaching the mic?" is answerable at a glance. ~12 updates/s.
    @Published private(set) var levels: [Float] = []
    /// Outcome message of the last utterance, shown in the bar after the
    /// pipeline finishes ("Sent: …" / "Heard nothing — …").
    @Published private(set) var lastResult: String?

    /// Rolling window size for `levels` (~4s at tap cadence). Read by
    /// the voice bar's waveform renderer to right-align the window.
    static let maxLevels = 48

    /// UID of the user-chosen input device; nil = system default.
    /// Persisted so the pick survives relaunch (UIDs are stable across
    /// reboots, unlike AudioDeviceIDs). With AirPods connected, macOS
    /// defaults input to their Bluetooth mic, which often delivers
    /// silence to HAL clients — pinning the built-in mic fixes it.
    /// Silence other audio while the mic is open and restore it when
    /// capture stops. Default on. Goes through `OtherAudioPauser`: playing
    /// media players are paused (Play/Pause key), everything else — games,
    /// calls — is muted with a CoreAudio process tap.
    @Published var pauseOtherAudioWhileDictating: Bool {
        didSet { UserDefaults.standard.set(pauseOtherAudioWhileDictating, forKey: Self.pauseOtherAudioKey) }
    }
    private static let pauseOtherAudioKey = "assistantDictationPauseOtherAudio"
    /// True while THIS listening session holds an `OtherAudioPauser`
    /// batch; cleared (and the batch exited) in `teardownCapture`, which
    /// every exit path — submit, watchdog, capture failure — runs through.
    private var holdsOtherAudioPause = false
    /// True while THIS listening session holds the app's player paused
    /// (`AudioNowPlaying.holdQuiet`); released in `teardownCapture` too.
    private var holdsOwnPlayerQuiet = false

    /// Opt-in second pass through Apple's on-device model after the
    /// deterministic cleanup. Off by default: see `TranscriptCleaner`.
    @Published var modelCleanupEnabled: Bool {
        didSet {
            TranscriptCleaner.isEnabled = modelCleanupEnabled
            if modelCleanupEnabled { TranscriptCleaner.warmUp() }
        }
    }

    @Published var inputDeviceUID: String? {
        didSet { UserDefaults.standard.set(inputDeviceUID, forKey: Self.inputUIDKey) }
    }
    private static let inputUIDKey = "assistantMicInputUID"

    init() {
        inputDeviceUID = UserDefaults.standard.string(forKey: Self.inputUIDKey)
        pauseOtherAudioWhileDictating = UserDefaults.standard.object(forKey: Self.pauseOtherAudioKey) as? Bool ?? true
        modelCleanupEnabled = TranscriptCleaner.isEnabled
        screenshotHotkeys = ScreenshotHotkeys(voice: self)
    }

    /// ⇧⌥0…9 while listening.
    private var screenshotHotkeys: ScreenshotHotkeys?

    /// Keeps the mic-test playback alive until it finishes.
    private var testPlayer: AVAudioPlayer?

    /// Where the final transcript goes. Decided by the caller at toggle
    /// time (start AND stop — the stop-time value wins, since that's where
    /// the user is when dictation ends; the HUD orb's stop keeps the
    /// start-time value).
    enum DeliveryTarget {
        /// Assistant tab visible: type into its PTY and submit with Return.
        case assistantSession(TerminalSession)
        /// Orchestrator frontmost, some other input focused: paste there.
        /// `projectRoot` is the selected project, whose dictation
        /// vocabulary is merged over the global one.
        case focusedInput(projectRoot: String?)
        /// Another app is frontmost: simulate ⌘V there (Accessibility).
        /// No project context — global vocabulary only.
        case otherApp

        /// Project whose `.orchestrator/dictation-vocabulary.md` applies.
        var projectRoot: String? {
            if case .focusedInput(let root) = self { return root }
            return nil
        }
    }
    private var deliveryTarget: DeliveryTarget?

    /// Fresh engine per listening session. Reusing one engine across
    /// repeated installTap/removeTap cycles is a known flakiness source,
    /// and a per-session instance means teardown can drop the whole thing.
    private var audioEngine: AVAudioEngine?
    private var eouManager: StreamingEouAsrManager?
    private var batchManager: AsrManager?

    /// Raw samples (16 kHz mono) of the utterance in progress, for its
    /// batch pass.
    private var segmentSamples: [Float] = []
    /// Index of the utterance in progress within the session.
    private var segmentIndex = 0
    /// When the streaming engine first decoded a word of this utterance.
    private var segmentSpeechStartedAt: Date?
    /// Batch passes run strictly in spoken order, each awaiting the last.
    private var segmentChain: Task<Void, Never>?
    /// Dictation: transcribed utterances and their spoken screenshots.
    private var dictation = DictationCollector()
    /// ⇧⌥<n> presses in the utterance in progress, placed in its text
    /// once the batch pass returns.
    private var keyMarks = KeyedScreenshotMarks()
    /// Samples captured this session (the no-audio watchdog's signal).
    private var sessionSampleCount = 0
    /// Peak |sample| this session — logged at stop so a silent-mic
    /// session (0.000) is distinguishable from a transcription failure.
    private var utterancePeak: Float = 0

    /// Notes session output; nil for dictation.
    private weak var notesSink: VoiceNotesSink?
    /// The session's silence-other-audio choice (dictation and notes have
    /// separate settings).
    private var silenceOtherAudioThisSession = true

    /// Nothing has been said for this long: drop the silence, keep the tail.
    private static let idleTrimThreshold = 16_000 * 30
    private static let idleTrimKeep = 16_000 * 2
    /// Talking without a pause for this long still cuts an utterance.
    private static let maxSegmentSamples = 16_000 * 120
    /// First audio-path error this session (resample/process), logged once.
    private var loggedAudioError = false
    private let batchConverter = AudioConverter()

    private var bufferContinuation: AsyncStream<AVAudioPCMBuffer>.Continuation?
    private var consumerTask: Task<Void, Never>?

    var isListening: Bool { status == .listening }

    // MARK: - Toggle

    func toggle(session: TerminalSession) {
        toggle(target: .assistantSession(session))
    }

    /// Stop + deliver to the target chosen when listening started (the
    /// HUD's orb tap — it must not re-decide the destination).
    func stopListening() {
        guard status == .listening else { return }
        Task { await self.stopAndSubmit(reason: "manual stop") }
    }

    func toggle(target: DeliveryTarget) {
        // A note-taking session owns the mic until ⇧⌥Space ends it.
        guard !isTakingNotes else { return }
        deliveryTarget = target
        switch status {
        case .listening:
            Task { await self.stopAndSubmit(reason: "manual stop") }
        case .idle, .ready, .error:
            sessionKind = .dictation
            notesSink = nil
            silenceOtherAudioThisSession = pauseOtherAudioWhileDictating
            Task { await self.startListening() }
        case .preparing, .finalizing, .testingMic:
            break // in-flight transition; ignore the tap
        }
    }

    /// Open a note-taking session: the mic stays open through any silence
    /// until `stopListening()`, and every utterance goes to `sink` as soon
    /// as it is transcribed. False when the mic is busy.
    @discardableResult
    func startNotes(sink: VoiceNotesSink, silenceOtherAudio: Bool) -> Bool {
        switch status {
        case .idle, .ready, .error: break
        case .listening, .finalizing, .preparing, .testingMic: return false
        }
        sessionKind = .notes
        notesSink = sink
        deliveryTarget = nil
        silenceOtherAudioThisSession = silenceOtherAudio
        Task { await self.startListening() }
        return true
    }

    /// Show `message` as the session's outcome in the HUD (a notes session
    /// reports its summary through here).
    func report(_ message: String) {
        lastResult = message
    }

    /// ⇧⌥<n> (`ScreenshotHotkeys`): capture `monitor` (nil = the display
    /// under the pointer) now; it lands in the text where the press came.
    func screenshotKey(monitor: Int?) {
        guard status == .listening else { return }
        let id = keyMarks.press(atSample: segmentSamples.count)
        Log.info("AssistantVoice: ⇧⌥\(monitor ?? 0) screenshot in utterance \(segmentIndex) at \(String(format: "%.1f", Double(segmentSamples.count) / 16000))s")
        switch sessionKind {
        case .notes: notesSink?.voiceNotesScreenshotKey(monitor: monitor, id: id)
        case .dictation: dictation.screenshotKey(monitor: monitor, id: id)
        }
    }

    /// Error out of the session; a notes session also tells its sink.
    private func fail(_ message: String) {
        status = .error(message)
        endNotes(error: message)
    }

    private func endNotes(error: String?) {
        guard sessionKind == .notes, let sink = notesSink else { return }
        notesSink = nil
        sink.voiceNotesEnded(error: error)
    }

    // MARK: - Start

    private func startListening() async {
        // 1. Mic permission (explicit request so denial is diagnosable
        //    here rather than as a silent all-zero input stream).
        let granted = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized:
                cont.resume(returning: true)
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .audio) { ok in cont.resume(returning: ok) }
            default:
                cont.resume(returning: false)
            }
        }
        guard granted else {
            fail("Microphone access denied — enable it in System Settings → Privacy & Security → Microphone → Orchestrator.")
            return
        }

        // 2. Models (first use downloads; later uses load from cache fast).
        do {
            try await ensureModels()
        } catch {
            fail("Speech model unavailable: \(error.localizedDescription)")
            return
        }
        guard let eou = eouManager else {
            fail("Speech model unavailable.")
            return
        }

        // 3. Fresh session state. No EOU callback: `consume` polls
        //    `eouDetected` after each buffer and cuts a segment there, in
        //    order with the audio, instead of stopping.
        await eou.reset()
        segmentSamples = []
        segmentIndex = 0
        segmentSpeechStartedAt = nil
        segmentChain = nil
        dictation = DictationCollector()
        keyMarks = KeyedScreenshotMarks()
        committedText = ""
        sessionSampleCount = 0
        utterancePeak = 0
        loggedAudioError = false
        partialText = ""
        levels = []
        lastResult = nil
        await installPartialCallback(on: eou)

        // 4. Buffer pipeline: tap → AsyncStream → single ordered consumer.
        let (stream, continuation) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)
        bufferContinuation = continuation
        consumerTask = Task { [weak self] in
            for await buffer in stream {
                guard let self else { return }
                await self.consume(buffer)
            }
        }

        // 5. Mic tap on a fresh engine. CRASH-SAFETY INVARIANT: the tap
        // closure runs on a realtime CoreAudio thread and must touch NO
        // main-actor state — it captures the (Sendable) continuation by
        // value only. An earlier version read `self?.bufferContinuation`
        // from the tap; the torn read raced teardown's nil-write on the
        // main thread and corrupted memory that later crashed an
        // unrelated SwiftUI button dispatch. yield-after-finish is a
        // documented no-op, so a straggler tap callback is harmless.
        switch await makeCaptureEngine(continuation: continuation) {
        case .success(let engine):
            audioEngine = engine
            // Pause other audio only once the mic is actually live, so a
            // failed capture start never leaves YouTube paused.
            holdsOtherAudioPause = OtherAudioPauser.enter(
                enabled: silenceOtherAudioThisSession, reason: "dictation")
            // Our own player isn't another app: pause it directly, setting
            // or not, so the mic never hears it.
            AudioNowPlaying.shared.holdQuiet()
            holdsOwnPlayerQuiet = true
            status = .listening
            armNoAudioWatchdog()
        case .failure(let message):
            teardownCapture()
            fail(message)
        }
    }

    /// Partials carry the segment they belong to, so a straggler from the
    /// utterance just cut never leaks into the next one.
    private func installPartialCallback(on eou: StreamingEouAsrManager) async {
        let index = segmentIndex
        await eou.setPartialCallback { [weak self] text in
            Task { @MainActor [weak self] in
                guard let self, self.status == .listening, self.segmentIndex == index else { return }
                if self.partialText.isEmpty, !text.isEmpty { self.segmentSpeechStartedAt = Date() }
                self.partialText = text
                if self.sessionKind == .notes {
                    self.notesSink?.voiceNotesPartial(text, segment: index)
                } else {
                    self.dictation.partial(text, segment: index)
                }
            }
        }
    }

    /// Build + start a capture engine: pin the user-chosen input device
    /// (if any), tap at the HARDWARE input format (`inputFormat`, not
    /// `outputFormat` — with Bluetooth mics the two can disagree and a
    /// mismatched tap yields silence), and route buffers into the given
    /// continuation. Shared by listening and the mic test.
    private enum CaptureSetup {
        case success(AVAudioEngine)
        case failure(String)
    }

    /// Serial queue for every AVAudioEngine / CoreAudio HAL call. HANG-SAFETY
    /// INVARIANT: never touch `AVAudioEngine` (construction, `inputNode`,
    /// `inputFormat`, `start`, `stop`, tap install/removal) on the main
    /// thread. Field hang report (2026-08-24): `engine.inputNode` →
    /// `AVAudioIOUnit::GetHWFormat` spun >30s in coreaudiod IPC while
    /// AirPods Max were mid route-change, with the HAL's
    /// `IOUnitConfigurationChanged` blocked on the same mutex — the app
    /// was force-quit as a "crash".
    ///
    /// A HAL call can also wedge FOREVER, not just for 30s: 2026-09-28 a
    /// build caught the default input on a vanishing
    /// `CADefaultDeviceAggregate` and `inputNode` → `GetHWFormat` →
    /// `GetSubDevices` spun for good. On a single serial queue every later
    /// session queued behind it and timed out — dictation was dead until
    /// relaunch. So a timed-out build retires its queue (`abandonAudioQueue`)
    /// and the next session gets a fresh one; the wedged thread is leaked.
    nonisolated private static var audioQueue: DispatchQueue {
        audioQueueLock.lock(); defer { audioQueueLock.unlock() }
        return audioQueueStorage
    }
    nonisolated private static let audioQueueLock = NSLock()
    nonisolated(unsafe) private static var audioQueueStorage = makeAudioQueue(generation: 0)
    nonisolated(unsafe) private static var audioQueueGeneration = 0

    nonisolated private static func makeAudioQueue(generation: Int) -> DispatchQueue {
        DispatchQueue(label: "orchestrator.assistant.audio.\(generation)", qos: .userInitiated)
    }

    /// Replace `queue` with a fresh one — only if it is still current, so
    /// two timeouts on the same wedged queue retire it once.
    nonisolated private static func abandonAudioQueue(_ queue: DispatchQueue) {
        audioQueueLock.lock(); defer { audioQueueLock.unlock() }
        guard audioQueueStorage === queue else { return }
        audioQueueGeneration += 1
        audioQueueStorage = makeAudioQueue(generation: audioQueueGeneration)
        Log.info("AssistantVoice: retired wedged audio queue — next capture uses generation \(audioQueueGeneration)")
    }

    /// How long the main actor waits for the HAL before giving up on a
    /// capture session (the build keeps running on `audioQueue` and
    /// self-cleans if it finishes late).
    nonisolated private static let captureStartTimeout: TimeInterval = 6

    /// Build + start the capture engine on `audioQueue`, resuming with
    /// `.failure` after `captureStartTimeout` if the HAL never answers.
    private func makeCaptureEngine(
        continuation: AsyncStream<AVAudioPCMBuffer>.Continuation
    ) async -> CaptureSetup {
        let uid = inputDeviceUID
        let gate = OneShotGate()
        let queue = Self.audioQueue
        return await withCheckedContinuation { (cont: CheckedContinuation<CaptureSetup, Never>) in
            queue.async {
                let setup = Self.buildCaptureEngine(inputDeviceUID: uid, continuation: continuation)
                if !gate.resume({ cont.resume(returning: setup) }) {
                    // Too late — nobody is listening. Quiesce what we built.
                    Log.info("AssistantVoice: capture engine came back after the timeout — discarding it")
                    if case .success(let engine) = setup {
                        engine.inputNode.removeTap(onBus: 0)
                        engine.stop()
                    }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.captureStartTimeout) {
                if gate.resume({
                    cont.resume(returning: .failure("The audio system is not responding (the input device is probably switching routes). Wait a few seconds and try again, or pick another input device from the mic menu."))
                }) {
                    Log.info("AssistantVoice: capture engine start timed out after \(Self.captureStartTimeout)s — HAL unresponsive")
                    Self.abandonAudioQueue(queue)
                }
            }
        }
    }

    /// Hand a no-longer-wanted engine to `audioQueue` for tap removal +
    /// stop. `AVAudioEngine` is not Sendable, but ownership transfers
    /// wholesale here: the caller drops its only reference first and never
    /// touches the engine again.
    nonisolated private static func quiesce(_ engine: AVAudioEngine) {
        let box = EngineBox(engine)
        audioQueue.async {
            box.engine.inputNode.removeTap(onBus: 0)
            if box.engine.isRunning { box.engine.stop() }
        }
    }

    /// Ownership-transfer wrapper for the non-Sendable engine (see `quiesce`).
    private struct EngineBox: @unchecked Sendable {
        let engine: AVAudioEngine
        init(_ engine: AVAudioEngine) { self.engine = engine }
    }

    /// Runs on `audioQueue` only (see the hang-safety invariant above).
    nonisolated private static func buildCaptureEngine(
        inputDeviceUID: String?,
        continuation: AsyncStream<AVAudioPCMBuffer>.Continuation
    ) -> CaptureSetup {
        // ALWAYS pin a concrete device — for "System Default" too. Left
        // unpinned, the input node intermittently reported a stale format
        // (48kHz A2DP-side for AirPods whose mic actually runs 24kHz HFP)
        // and the tap then never fired at all. Resolving + pinning the
        // default makes it behave exactly like an explicit selection,
        // which the field logs show always reads the real rate.
        let device: AudioInputDevices.InputDevice?
        var deviceLabel: String
        if let uid = inputDeviceUID {
            if let d = AudioInputDevices.device(forUID: uid) {
                device = d
                deviceLabel = d.name
            } else {
                device = AudioInputDevices.systemDefault()
                deviceLabel = (device?.name ?? "unknown") + " (saved device unavailable — using system default)"
            }
        } else {
            device = AudioInputDevices.systemDefault()
            deviceLabel = "system default → \(device?.name ?? "unknown")"
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode

        if let device {
            var pinned = AudioInputDevices.pin(device, on: engine)
            if !pinned {
                // Transient 'nope' (unsupported-operation) has been seen
                // once in the field right around a route change — the HAL
                // settles quickly, so retry once before giving up.
                usleep(150_000)
                pinned = AudioInputDevices.pin(device, on: engine)
            }
            guard pinned else {
                // Quiesce the half-configured engine before it deallocs —
                // dropping an engine whose input AU was created but never
                // started mid-HAL-configuration is a teardown hazard.
                engine.stop()
                return .failure("Could not switch capture to \(device.name) — try another input device from the mic menu.")
            }
        }

        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            engine.stop()
            return .failure("Input device \(deviceLabel) reports no usable format — pick a different input device from the mic menu.")
        }
        Log.info("AssistantVoice: capturing from \(deviceLabel) — \(format.sampleRate)Hz ch=\(format.channelCount)")
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            continuation.yield(buffer)
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            return .failure("Could not start audio capture from \(deviceLabel): \(error.localizedDescription)")
        }
        return .success(engine)
    }

    /// One-shot no-audio watchdog: if the engine "started" but no tap
    /// callback delivers a single buffer within the grace period, the
    /// session is dead air (the stale-route failure mode) — stop it and
    /// say so instead of letting the user talk to a dead mic.
    private func armNoAudioWatchdog() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.status == .listening, self.sessionSampleCount == 0 else { return }
            self.teardownCapture()
            self.levels = []
            self.fail("No audio is arriving from the selected input. Re-select the device from the mic menu (or run Test Microphone).")
            Log.info("AssistantVoice: no-audio watchdog fired — zero buffers 1.5s after engine start")
        }
    }

    // MARK: - Tests

    /// Mic test: 2s capture from the selected device (live waveform),
    /// then immediate playback of the recording — "can it hear me?"
    /// answered end-to-end without involving the STT models.
    func testMic() {
        guard status == .idle || status == .ready || isErrorStatus else { return }
        Task { await self.runMicTest() }
    }

    private var isErrorStatus: Bool {
        if case .error = status { return true }
        return false
    }

    private func runMicTest() async {
        lastResult = nil
        levels = []
        var captured: [Float] = []
        var peak: Float = 0

        let (stream, continuation) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)
        bufferContinuation = continuation
        consumerTask = Task { [weak self] in
            for await buffer in stream {
                guard let self else { return }
                await MainActor.run {
                    guard let samples = try? self.batchConverter.resampleBuffer(buffer) else { return }
                    captured.append(contentsOf: samples)
                    var sumSquares: Float = 0
                    for s in samples {
                        if abs(s) > peak { peak = abs(s) }
                        sumSquares += s * s
                    }
                    let rms = samples.isEmpty ? 0 : sqrt(sumSquares / Float(samples.count))
                    self.levels.append(min(1, rms * 4))
                    if self.levels.count > Self.maxLevels {
                        self.levels.removeFirst(self.levels.count - Self.maxLevels)
                    }
                }
            }
        }

        switch await makeCaptureEngine(continuation: continuation) {
        case .success(let engine):
            audioEngine = engine
            status = .testingMic
        case .failure(let message):
            teardownCapture()
            status = .error(message)
            return
        }

        try? await Task.sleep(nanoseconds: 2_000_000_000)
        teardownCapture()
        levels = []

        let seconds = Double(captured.count) / 16000.0
        Log.info("AssistantVoice: mic test — audio \(String(format: "%.1f", seconds))s peak=\(String(format: "%.3f", peak))")
        if peak < 0.01 {
            lastResult = "Mic test: SILENCE (peak \(String(format: "%.3f", peak))) — this input isn't hearing you. Pick another device from the mic menu."
            status = .ready
            return
        }
        // Play the recording back so the ears confirm what the meter says.
        do {
            let wav = try AudioWAV.data(from: captured, sampleRate: 16000, normalize: true)
            let player = try AVAudioPlayer(data: wav)
            testPlayer = player
            player.play()
            lastResult = "Mic test OK (peak \(String(format: "%.2f", peak))) — playing your recording back."
        } catch {
            lastResult = "Mic captured audio (peak \(String(format: "%.2f", peak))) but playback failed: \(error.localizedDescription)"
        }
        status = .ready
    }

    /// Voice-output test: speak a fixed line through the in-app Narrator
    /// (embedded Kokoro, falls back to the venv) — verifies TTS and the
    /// output route in one shot. Output follows the system default
    /// output device.
    func testVoice() {
        lastResult = "Speaking a test line through the assistant voice…"
        Narrator.speak("Hello! This is your assistant's voice. If you can hear me, output is working.")
    }

    /// Ordered consumer: feed the streaming engine and accumulate 16 kHz
    /// samples for the batch pass; cut a segment at each end of utterance.
    /// Runs off the audio thread.
    private func consume(_ buffer: AVAudioPCMBuffer) async {
        guard status == .listening, let eou = eouManager else { return }
        do {
            let samples = try batchConverter.resampleBuffer(buffer)
            segmentSamples.append(contentsOf: samples)
            sessionSampleCount += samples.count
            var sumSquares: Float = 0
            for s in samples {
                if abs(s) > utterancePeak { utterancePeak = abs(s) }
                sumSquares += s * s
            }
            // RMS per buffer → rolling waveform. Scaled ×4 because speech
            // RMS rarely exceeds ~0.25; clamped to 1.
            let rms = samples.isEmpty ? 0 : sqrt(sumSquares / Float(samples.count))
            levels.append(min(1, rms * 4))
            if levels.count > Self.maxLevels { levels.removeFirst(levels.count - Self.maxLevels) }
        } catch {
            logAudioErrorOnce("resample failed: \(error)")
        }
        do {
            _ = try await eou.process(audioBuffer: buffer)
        } catch {
            logAudioErrorOnce("eou.process failed: \(error)")
        }
        guard status == .listening else { return }
        if await eou.eouDetected {
            await cutSegment(on: eou, reason: "end of utterance")
        } else if segmentSamples.count > Self.maxSegmentSamples {
            await cutSegment(on: eou, reason: "length cap")
        } else if partialText.isEmpty, segmentSamples.count > Self.idleTrimThreshold {
            // Nothing said yet: a long silence would only slow the next
            // batch pass. Keep its tail in case speech starts in it.
            let dropped = segmentSamples.count - Self.idleTrimKeep
            segmentSamples.removeFirst(dropped)
            keyMarks.trimmed(dropped)
        }
    }

    // MARK: - Segments

    /// End the utterance in progress: queue its audio for the batch pass
    /// and restart the streaming engine for the next one. The mic keeps
    /// running — a pause never ends a session.
    private func cutSegment(on eou: StreamingEouAsrManager, reason: String) async {
        guard status == .listening else { return }
        enqueueSegment(samples: segmentSamples, streamed: partialText, marks: keyMarks.take(), reason: reason)
        segmentSamples = []
        segmentSpeechStartedAt = nil
        segmentIndex += 1
        partialText = ""
        await eou.reset()
        await installPartialCallback(on: eou)
    }

    /// Transcribe one utterance after the ones before it, then hand it on
    /// with its ⇧⌥<n> screenshots in place: dictation collects it, notes
    /// deliver it cleaned.
    private func enqueueSegment(samples: [Float], streamed: String, marks: [KeyedScreenshotMarks.Mark], reason: String) {
        let previous = segmentChain
        let kind = sessionKind
        let index = segmentIndex
        let startedAt = segmentSpeechStartedAt
        let endedAt = Date()
        segmentChain = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            let (text, words) = await self.transcribe(samples, streamed: streamed, index: index, reason: reason)
            let chunks = KeyedScreenshotMarks.chunks(text: text, words: words, marks: marks,
                                                     duration: Double(samples.count) / 16000)
            guard !chunks.isEmpty else { return }
            switch kind {
            case .dictation:
                await self.dictation.add(chunks, segment: index)
                self.committedText = self.dictation.transcript.preview
            case .notes:
                let vocabulary = DictationVocabulary.load()
                var cleaned: [UtteranceChunk] = []
                for chunk in chunks {
                    if case .text(let prose) = chunk {
                        cleaned.append(.text(await TranscriptCleaner.clean(prose, vocabulary: vocabulary)))
                    } else {
                        cleaned.append(chunk)
                    }
                }
                await self.notesSink?.voiceNotesUtterance(
                    VoiceUtterance(segment: index, chunks: cleaned, speechStartedAt: startedAt, endedAt: endedAt))
            }
        }
    }

    /// Batch pass with the 0.6B model over one utterance, with its word
    /// timings; the streamed text (untimed) is the fallback. Silent audio
    /// skips the model — a batch pass over room tone can hallucinate a word.
    private func transcribe(_ samples: [Float], streamed: String, index: Int, reason: String) async -> (String, [WordTiming]) {
        var peak: Float = 0
        for s in samples where abs(s) > peak { peak = abs(s) }
        var text = streamed
        var words: [WordTiming] = []
        var batchNote = "skipped"
        if let batch = batchManager, samples.count > 1600, peak >= 0.01 || !streamed.isEmpty { // >0.1s
            do {
                var state = try TdtDecoderState()
                let result = try await batch.transcribe(samples, decoderState: &state)
                let polished = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                batchNote = polished.isEmpty ? "<empty>" : polished
                if !polished.isEmpty {
                    text = polished
                    words = buildWordTimings(from: result.tokenTimings ?? [])
                }
            } catch {
                batchNote = "failed: \(error)"
            }
        }
        // Diagnostic line: duration + peak separate a silent mic from a
        // transcription failure.
        let seconds = Double(samples.count) / 16000.0
        Log.info("AssistantVoice: utterance \(index) (\(reason)) — audio \(String(format: "%.1f", seconds))s peak=\(String(format: "%.3f", peak)) streamed=\(streamed.isEmpty ? "<empty>" : streamed) batch=\(batchNote)")
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), words)
    }

    /// The audio path errors per-buffer (~12/s) — log the first per
    /// session so the log shows the failure without drowning in it.
    private func logAudioErrorOnce(_ message: String) {
        guard !loggedAudioError else { return }
        loggedAudioError = true
        Log.info("AssistantVoice: \(message)")
    }

    // MARK: - Stop + submit

    private func stopAndSubmit(reason: String) async {
        guard status == .listening else { return }
        status = .finalizing
        teardownCapture()

        // The utterance in progress becomes the last segment.
        var streamed = partialText
        if let eou = eouManager {
            do {
                let finished = try await eou.finish()
                if !finished.isEmpty { streamed = finished }
            } catch {
                Log.info("AssistantVoice: eou.finish failed: \(error)")
            }
        }
        enqueueSegment(samples: segmentSamples, streamed: streamed, marks: keyMarks.take(), reason: reason)
        segmentSamples = []
        await segmentChain?.value
        segmentChain = nil

        let seconds = Double(sessionSampleCount) / 16000.0
        Log.info("AssistantVoice: \(reason) — session \(String(format: "%.1f", seconds))s peak=\(String(format: "%.3f", utterancePeak)) utterances=\(segmentIndex + 1)")
        partialText = ""
        levels = []
        if sessionKind == .notes {
            endNotes(error: nil)
            status = .ready
            return
        }

        let collected = dictation
        dictation = DictationCollector()
        committedText = ""
        // Cleanup of the prose: deterministic filler strip + vocabulary
        // rules always; the on-device model pass only when the user opted
        // in from the mic menu (see TranscriptCleaner — measured a net
        // loss by default). Screenshot paths are never cleaned.
        let vocabulary = DictationVocabulary.load(projectRoot: deliveryTarget?.projectRoot)
        let cleaned = await collected.finish { await TranscriptCleaner.clean($0, vocabulary: vocabulary) }
        let peak = utterancePeak
        if cleaned.isEmpty {
            // Distinguish the failure classes for the user, not just the
            // log: a screenshot that failed, a silent mic, models
            // producing nothing.
            if let failure = collected.failures.last {
                lastResult = "Screenshot failed: \(failure)"
            } else {
                lastResult = peak < 0.01
                    ? "Heard nothing — the mic delivered silence (peak \(String(format: "%.3f", peak))). Check the input device in System Settings → Sound."
                    : "Audio captured (peak \(String(format: "%.2f", peak))) but transcription came back empty."
            }
            status = .ready
            return
        }
        if cleaned != collected.transcript.preview { Log.info("AssistantVoice: delivering → \(Narrator.logPreview(cleaned))") }
        lastResult = await VoiceDelivery.deliver(cleaned, to: deliveryTarget)
        if let failure = collected.failures.last {
            lastResult = (lastResult ?? "") + " — screenshot failed: \(failure)"
        }
        status = .ready
    }

    private func teardownCapture() {
        if holdsOtherAudioPause {
            holdsOtherAudioPause = false
            OtherAudioPauser.exit(entered: true, reason: "dictation")
        }
        if holdsOwnPlayerQuiet {
            holdsOwnPlayerQuiet = false
            AudioNowPlaying.shared.releaseQuiet()
        }
        if let engine = audioEngine {
            audioEngine = nil
            // Off-main: `stop()` on a Bluetooth device mid route-change
            // can block in the HAL for tens of seconds (hang-safety
            // invariant on `audioQueue`). The engine outlives `self`'s
            // reference until the block runs — that's the point.
            Self.quiesce(engine)
        }
        bufferContinuation?.finish()
        bufferContinuation = nil
        consumerTask?.cancel()
        consumerTask = nil
    }

    // MARK: - Models

    private func ensureModels() async throws {
        if eouManager != nil, batchManager != nil { return }
        status = .preparing(detail: "Loading speech models…")

        let progress: ProgressHandler = { [weak self] p in
            let pct = Int(p.fractionCompleted * 100)
            let detail: String
            switch p.phase {
            case .listing: detail = "Preparing speech model download…"
            case .downloading(let done, let total):
                detail = "Downloading speech models… \(pct)% (\(done)/\(total) files)"
            case .compiling(let name):
                detail = "Compiling \(name)…"
            }
            Task { @MainActor [weak self] in
                guard let self, case .preparing = self.status else { return }
                self.status = .preparing(detail: detail)
            }
        }

        if eouManager == nil {
            let eou = StreamingEouAsrManager(chunkSize: .ms320)
            try await eou.loadModels(progressHandler: progress)
            eouManager = eou
        }
        if batchManager == nil {
            // v2 = the English-only Parakeet TDT 0.6B bundle — the
            // English-best pick from the model research.
            let models = try await AsrModels.downloadAndLoad(version: .v2, progressHandler: progress)
            let manager = AsrManager(models: models)
            try await manager.loadModels(models)
            batchManager = manager
        }
    }
}

/// One finished utterance of a notes session, cleaned (filler words,
/// dictation vocabulary).
struct VoiceUtterance {
    let segment: Int
    /// Prose and ⇧⌥<n> screenshots in spoken order.
    let chunks: [UtteranceChunk]
    /// When the first word was decoded (nil if the streaming engine heard
    /// none and only the batch pass did).
    let speechStartedAt: Date?
    /// When the pause that ended it was detected.
    let endedAt: Date
}

/// Receives a notes session (`AssistantVoiceController.startNotes`).
@MainActor
protocol VoiceNotesSink: AnyObject {
    /// Live text of the utterance in progress.
    func voiceNotesPartial(_ text: String, segment: Int)
    /// ⇧⌥<n> was pressed: capture now; utterance chunks place it by `id`.
    func voiceNotesScreenshotKey(monitor: Int?, id: Int)
    /// One utterance, in spoken order; the next waits for this to return.
    func voiceNotesUtterance(_ utterance: VoiceUtterance) async
    /// The session is over: the user ended it and every utterance has been
    /// delivered (`error` nil), or the capture failed.
    func voiceNotesEnded(error: String?)
}

/// Resume-exactly-once guard for racing a HAL call against a timeout.
private final class OneShotGate: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false

    /// Runs `body` and returns true only for the first caller.
    func resume(_ body: () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if fired { return false }
        fired = true
        body()
        return true
    }
}
