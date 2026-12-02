import AppKit
import Carbon.HIToolbox
import Combine
import OrchestratorCore
import SwiftUI

/// A voice note-taking session (⇧⌥Space). Opens a new note, keeps the mic
/// open through any silence until ⇧⌥Space again, writes each utterance
/// into the note as soon as it is transcribed, and turns "screenshot 1" /
/// "screenshot 2" — or ⇧⌥1 / ⇧⌥2, placed where in the speech the key was
/// pressed — into a capture of that monitor saved next to the note and
/// shown inline (`NoteVoiceCommands` has the grammar; captures fire
/// early from the live transcript — `SpokenScreenshots`).
@MainActor
final class NoteTakingController: ObservableObject, VoiceNotesSink {
    static let shared = NoteTakingController()

    enum Phase: Equatable {
        case idle
        /// Mic open (or the speech models still loading).
        case recording
        /// The user ended it; the last utterance is being transcribed.
        case finishing
    }

    struct Notice: Equatable {
        let text: String
        let isError: Bool
        let at: Date
    }

    @Published private(set) var phase: Phase = .idle
    /// Folder id of the note being recorded.
    @Published private(set) var activeNoteID: String?
    /// The recorded note as it grows (the file is rewritten per utterance).
    @Published private(set) var liveDocument: NoteDocument?
    /// Live transcript of the utterance in progress.
    @Published private(set) var livePartial = ""
    /// Latest event of the session: a capture, or why one failed.
    @Published private(set) var notice: Notice?

    /// Silence other audio for the whole session (separate from the
    /// dictation setting: a note session can run for an hour).
    @Published var silenceOtherAudio: Bool {
        didSet { UserDefaults.standard.set(silenceOtherAudio, forKey: Self.silenceKey) }
    }
    private static let silenceKey = "notesSilenceOtherAudio"

    /// A gap this long between utterances starts a new paragraph.
    private static let paragraphPause: TimeInterval = 4

    private let library = NotesLibrary.shared
    private let voice = AssistantVoiceController.shared
    private var store: NoteStore { library.store }

    private var lastUtteranceEndedAt: Date?
    private var forceNewParagraph = true
    /// ⇧⌥Space pressed again while the models were still loading.
    private var stopWhenListening = false
    private var statusObserver: AnyCancellable?

    /// The session's spoken screenshots, saved next to the note.
    private var shots: SpokenScreenshots?
    /// Screenshot names handed out but maybe not written yet.
    private var reservedFiles: Set<String> = []

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private init() {
        silenceOtherAudio = UserDefaults.standard.object(forKey: Self.silenceKey) as? Bool ?? true
        statusObserver = voice.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, self.phase != .idle else { return }
                switch status {
                case .listening where self.stopWhenListening:
                    self.stopWhenListening = false
                    self.voice.stopListening()
                case .finalizing:
                    // Ended from the HUD orb rather than `stop()`.
                    self.phase = .finishing
                default:
                    break
                }
            }
    }

    var isActive: Bool { phase != .idle }

    private var hotkey: GlobalHotkey?

    /// Install the system-wide ⇧⌥Space toggle (once).
    func installHotkey(onPress: @escaping () -> Void) {
        guard hotkey == nil else { return }
        hotkey = GlobalHotkey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey | shiftKey), id: 2) {
            // Notes switched off (Settings ▸ Features): the key does nothing.
            if FeatureSettings.isOn(.notes) { onPress() }
        }
        if hotkey == nil { Log.info("Notes: ⇧⌥Space hotkey registration failed") }
    }

    func toggle() {
        switch phase {
        case .idle: start()
        case .recording: stop()
        case .finishing: break
        }
    }

    // MARK: - Session

    func start() {
        guard phase == .idle else { return }
        let now = Date()
        let id: String
        do {
            id = try store.create(at: now)
        } catch {
            post("Could not create a note: \(error.localizedDescription)", isError: true)
            NSSound.beep()
            return
        }
        guard voice.startNotes(sink: self, silenceOtherAudio: silenceOtherAudio) else {
            try? FileManager.default.removeItem(atPath: store.folder(for: id))
            post("The microphone is busy — finish the dictation first.", isError: true)
            NSSound.beep()
            return
        }
        activeNoteID = id
        liveDocument = (try? store.load(id)) ?? NoteDocument(title: NoteStore.defaultTitle(for: now))
        livePartial = ""
        notice = nil
        lastUtteranceEndedAt = nil
        forceNewParagraph = true
        stopWhenListening = false
        reservedFiles = []
        // `unowned`: the controller is the app-lifetime `shared` instance.
        shots = SpokenScreenshots(logTag: "Notes") { [unowned self] monitor, date in
            self.reserveScreenshot(noteID: id, monitor: monitor, at: date)
        }
        phase = .recording
        library.noteChanged(id)
        library.selectedID = id
        if !NSApp.isActive { NSSound(contentsOfFile: Self.beginRecordSound, byReference: true)?.play() }
        Log.info("Notes: session started → \(id)")
    }

    func stop() {
        guard phase == .recording else { return }
        phase = .finishing
        switch voice.status {
        case .listening:
            voice.stopListening()
        case .preparing:
            // Models still loading: end as soon as the mic opens.
            stopWhenListening = true
        default:
            break // already finishing
        }
    }

    // MARK: - VoiceNotesSink

    func voiceNotesPartial(_ text: String, segment: Int) {
        guard phase != .idle, activeNoteID != nil else { return }
        livePartial = text
        shots?.partial(text, segment: segment)
    }

    func voiceNotesScreenshotKey(monitor: Int?, id: Int) {
        guard phase != .idle else { return }
        shots?.keyPressed(monitor: monitor, id: id)
    }

    func voiceNotesUtterance(_ utterance: VoiceUtterance) async {
        guard let id = activeNoteID, var doc = liveDocument else { return }
        livePartial = ""
        var newParagraph = forceNewParagraph
        if let last = lastUtteranceEndedAt, let started = utterance.speechStartedAt,
           started.timeIntervalSince(last) > Self.paragraphPause {
            newParagraph = true
        }
        lastUtteranceEndedAt = utterance.endedAt

        for chunk in utterance.chunks {
            switch chunk {
            case .keyedScreenshot(let id):
                let result = await shots?.keyedShot(id: id) ?? .failure(NoteCaptureError("The note session has ended."))
                insert(result, into: &doc, newParagraph: &newParagraph, sound: false)
                liveDocument = doc
            case .text(let prose):
                for part in NoteVoiceCommands.parse(prose) {
                    switch part {
                    case .text(let text):
                        doc.appendText(text, newParagraph: newParagraph)
                        newParagraph = false
                    case .paragraphBreak:
                        newParagraph = true
                    case .screenshot(let monitor):
                        let result = await shots?.shot(monitor: monitor, segment: utterance.segment)
                            ?? .failure(NoteCaptureError("The note session has ended."))
                        insert(result, into: &doc, newParagraph: &newParagraph, sound: true)
                    }
                    liveDocument = doc
                }
            }
        }
        forceNewParagraph = newParagraph
        shots?.settle(segment: utterance.segment)
        save(doc, id: id)
    }

    func voiceNotesEnded(error: String?) {
        guard let id = activeNoteID else {
            phase = .idle
            return
        }
        shots?.settleAll()
        shots = nil
        let doc = liveDocument ?? NoteDocument(title: NoteStore.defaultTitle(for: Date()))
        let summary: String
        if doc.blocks.isEmpty {
            // Nothing said, nothing captured: don't leave an empty note behind.
            try? FileManager.default.removeItem(atPath: store.folder(for: id))
            summary = error ?? "Nothing was said — the empty note was discarded."
        } else {
            save(doc, id: id)
            let words = doc.blocks.reduce(0) { n, block in
                if case .text(let t) = block { return n + DictationCleanup.wordCount(t) }
                return n
            }
            let shots = doc.imageCount
            summary = "Note saved — \(words) word\(words == 1 ? "" : "s"), \(shots) screenshot\(shots == 1 ? "" : "s")"
                + (error.map { ". Stopped early: \($0)" } ?? ".")
        }
        if let error { post(error, isError: true) }
        voice.report(summary)
        Log.info("Notes: session ended → \(id): \(summary)")
        phase = .idle
        activeNoteID = nil
        liveDocument = nil
        livePartial = ""
        stopWhenListening = false
        library.noteChanged(id)
        if !doc.blocks.isEmpty { library.generateTitle(for: id, onlyIfUntitled: true) }
        if !NSApp.isActive { NSSound(contentsOfFile: Self.endRecordSound, byReference: true)?.play() }
    }

    // MARK: - Screenshots

    /// A capture's picture (its own paragraph), or why it failed.
    private func insert(_ result: Result<SpokenScreenshots.Shot, NoteCaptureError>, into doc: inout NoteDocument,
                        newParagraph: inout Bool, sound: Bool) {
        switch result {
        case .success(let shot):
            let caption = "\(shot.label) · \(shot.displayName) · \(Self.timeFormatter.string(from: shot.takenAt))"
            doc.appendImage(file: shot.url.lastPathComponent, caption: caption)
            newParagraph = true
            post("Captured \(caption)", isError: false)
            if sound { SpokenScreenshots.playShutter() }
        case .failure(let error):
            post(error.message, isError: true)
            if sound { NSSound(named: "Basso")?.play() }
        }
    }

    /// A free name in the note's folder for a capture taken now.
    private func reserveScreenshot(noteID: String, monitor: Int?, at date: Date) -> URL {
        let file = store.screenshotFileName(id: noteID, monitor: monitor, at: date, taken: reservedFiles)
        reservedFiles.insert(file)
        return URL(fileURLWithPath: store.folder(for: noteID)).appendingPathComponent(file)
    }

    // MARK: - Helpers

    private func save(_ doc: NoteDocument, id: String) {
        do {
            try store.save(doc, id: id)
        } catch {
            post("Could not save the note: \(error.localizedDescription)", isError: true)
        }
        library.noteChanged(id)
    }

    private func post(_ text: String, isError: Bool) {
        notice = Notice(text: text, isError: isError, at: Date())
        if isError { Log.info("Notes: \(text)") }
    }

    private static let soundsDir = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/"
    static let beginRecordSound = soundsDir + "begin_record.caf"
    static let endRecordSound = soundsDir + "end_record.caf"
}
