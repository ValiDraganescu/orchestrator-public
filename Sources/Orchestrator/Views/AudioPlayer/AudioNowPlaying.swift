import AppKit
import Combine
import MediaPlayer
import SwiftUI
import OrchestratorCore

/// Where the player's next track comes from: the folder of the file the
/// viewer opened, or the Audio tab's playlist.
struct AudioQueue {
    /// The track `offset` places from `current` (Next / Previous, the
    /// media keys); nil past the end.
    var track: @MainActor (_ current: URL, _ offset: Int) -> URL?
    /// What follows `current` when it plays to its end; nil to stop.
    var atEnd: @MainActor (_ current: URL) -> URL?
    /// The player moved from one track to another.
    var moved: @MainActor (_ from: URL, _ to: URL) -> Void = { _, _ in }
    /// Another queue took the player over.
    var resigned: @MainActor () -> Void = {}
}

/// The app's one audio player, behind the Audio tab and every
/// `AudioPlayerPreview`. A track keeps playing when its view goes away
/// (another project, tab or file); a newly selected audio file, or a
/// playlist track, takes it over. It plays through the system's Now
/// Playing (Control Center, the menu bar, the media keys and headphone
/// buttons): title, artist, artwork, position, play / pause, next /
/// previous track and scrubbing.
///
/// Autoplay plays a file as soon as the viewer opens it; Auto-advance moves
/// the viewer on to the next audio file in the folder when a track ends
/// (`AudioFolder`). Both are kept across launches. The playlist brings its
/// own queue (`AudioPlaylistStore`).
@MainActor
final class AudioNowPlaying: ObservableObject {
    static let shared = AudioNowPlaying()

    let playback = MediaPlayback()
    /// The loaded track's tags and artwork; nil until read.
    @Published private(set) var details: MediaDetails?

    @Published var autoplays = UserDefaults.standard.object(forKey: AudioNowPlaying.autoplayKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoplays, forKey: Self.autoplayKey) }
    }
    @Published var autoAdvances = UserDefaults.standard.bool(forKey: AudioNowPlaying.autoAdvanceKey) {
        didSet { UserDefaults.standard.set(autoAdvances, forKey: Self.autoAdvanceKey) }
    }

    /// The Audio tab's visualizer (`AudioVisualizer`), off by default.
    @Published var showsVisualizer = UserDefaults.standard.bool(forKey: AudioNowPlaying.visualizerKey) {
        didSet { UserDefaults.standard.set(showsVisualizer, forKey: Self.visualizerKey) }
    }
    @Published var visualizerStyle = UserDefaults.standard.string(forKey: AudioNowPlaying.visualizerStyleKey)
        .flatMap(VisualizerStyle.init(rawValue:)) ?? .spectrum {
        didSet { UserDefaults.standard.set(visualizerStyle.rawValue, forKey: Self.visualizerStyleKey) }
    }

    private static let autoplayKey = "audioPlayer.autoplays"
    private static let autoAdvanceKey = "audioPlayer.autoAdvances"
    private static let visualizerKey = "audioPlayer.visualizer"
    private static let visualizerStyleKey = "audioPlayer.visualizerStyle"

    private var queue: AudioQueue?
    private var detailsTask: Task<Void, Never>?
    private var subscriptions = Set<AnyCancellable>()
    /// The position last given to Now Playing, and when, to tell a seek
    /// from the clock simply moving on.
    private var reported: (time: Double, at: Date) = (0, .distantPast)
    /// Dictation is listening (`holdQuiet`): how many holds are open, and
    /// whether the first one paused a playing track.
    private var quietHolds = 0
    private var resumesAfterQuiet = false
    /// Play / pause from the media keys is dropped until then: while
    /// dictation listens, and a second past it. `OtherAudioPauser` taps
    /// Play/Pause around dictation to pause other apps, and when we hold
    /// Now Playing the key comes to us instead.
    private var ignoresPlayKeysUntil = Date.distantPast

    private init() {
        playback.prepareItem = { AudioSampleTap.attach(to: $0) }
        playback.onFinished = { [weak self] in
            guard let self, let queue, let current = playback.url, let next = queue.atEnd(current) else { return }
            move(from: current, to: next, queue: queue)
        }
        playback.$isPlaying.dropFirst().sink { [weak self] _ in self?.publishSoon() }.store(in: &subscriptions)
        playback.$duration.dropFirst().sink { [weak self] _ in self?.publishSoon() }.store(in: &subscriptions)
        playback.$rate.dropFirst().sink { [weak self] _ in self?.publishSoon() }.store(in: &subscriptions)
        playback.clock.$time.sink { [weak self] time in self?.clockMoved(to: time) }.store(in: &subscriptions)
        registerRemoteCommands()
    }

    /// The file viewer shows `url`: load it (playing it with Autoplay on)
    /// unless it's what's already loaded. Next steps through its folder; the
    /// viewer's place follows (`followAudioTrack`).
    func open(_ url: URL, autoplay: Bool, follow: ((String, String) -> Void)?) {
        guard playback.url != url else { return }
        take(AudioQueue(
            track: { current, offset in AudioFolder.track(after: current.path, offset: offset).map(URL.init(fileURLWithPath:)) },
            atEnd: { [weak self] current in
                guard self?.autoAdvances == true else { return nil }
                return AudioFolder.track(after: current.path).map(URL.init(fileURLWithPath:))
            },
            moved: { from, to in follow?(from.path, to.path) }))
        load(url, autoplay: autoplay)
    }

    /// Plays `url` from `queue` (the playlist).
    func play(_ url: URL, queue: AudioQueue) {
        take(queue)
        if playback.url == url {
            if !playback.isPlaying { playback.togglePlay() }
        } else {
            load(url, autoplay: true)
        }
    }

    /// The file changed on disk: reload it in place, if it's the one loaded.
    func reload(_ url: URL) {
        guard playback.url == url else { return }
        load(url, autoplay: false)
    }

    /// The track `offset` places along the queue, playing. False past
    /// either end.
    @discardableResult
    func step(_ offset: Int) -> Bool {
        guard let queue, let current = playback.url, let next = queue.track(current, offset) else { return false }
        move(from: current, to: next, queue: queue)
        return true
    }

    /// Dictation started listening: pause, so the mic doesn't hear the
    /// track. `releaseQuiet` resumes it, if it was playing.
    func holdQuiet() {
        quietHolds += 1
        ignoresPlayKeysUntil = .distantFuture
        guard quietHolds == 1 else { return }
        resumesAfterQuiet = playback.isPlaying
        if resumesAfterQuiet { playback.togglePlay() }
    }

    func releaseQuiet() {
        guard quietHolds > 0 else { return }
        quietHolds -= 1
        guard quietHolds == 0 else { return }
        ignoresPlayKeysUntil = Date().addingTimeInterval(1)
        if resumesAfterQuiet, !playback.isPlaying { playback.togglePlay() }
        resumesAfterQuiet = false
    }

    /// Previous track, or the start of this one when it's past 3s
    /// (every music player's rule).
    func previous() {
        if playback.currentTime > 3 || !step(-1) { playback.seek(to: 0) }
    }

    private func take(_ queue: AudioQueue) {
        self.queue?.resigned()
        self.queue = queue
    }

    private func move(from current: URL, to next: URL, queue: AudioQueue) {
        // Loaded first, so a viewer that follows finds it already loaded.
        load(next, autoplay: true)
        queue.moved(current, next)
    }

    private func load(_ url: URL, autoplay: Bool) {
        playback.load(url, autoplay: autoplay)
        details = nil
        publish()
        detailsTask?.cancel()
        detailsTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .utility) { await MediaDetails.load(url: url) }.value
            guard !Task.isCancelled, let self, self.playback.url == url else { return }
            self.details = loaded
            self.publish()
        }
    }

    // MARK: Now Playing

    /// The handlers may run off the main thread: each hops to it.
    private func registerRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (AudioNowPlaying, MPRemoteCommandEvent) -> Void) {
            command.addTarget { [weak self] event in
                Task { @MainActor in if let self { action(self, event) } }
                return .success
            }
        }
        on(center.playCommand) { player, _ in if player.takesPlayKeys { player.setPlaying(true) } }
        on(center.pauseCommand) { player, _ in if player.takesPlayKeys { player.setPlaying(false) } }
        on(center.togglePlayPauseCommand) { player, _ in if player.takesPlayKeys { player.playback.togglePlay() } }
        on(center.nextTrackCommand) { player, _ in player.step(1) }
        on(center.previousTrackCommand) { player, _ in player.previous() }
        on(center.changePlaybackPositionCommand) { player, event in
            if let event = event as? MPChangePlaybackPositionCommandEvent { player.playback.seek(to: event.positionTime) }
        }
    }

    private var takesPlayKeys: Bool { Date() >= ignoresPlayKeysUntil }

    private func setPlaying(_ playing: Bool) {
        if playing != playback.isPlaying { playback.togglePlay() }
    }

    /// After the player's own state settles (its publishers fire in
    /// `willSet`).
    private func publishSoon() {
        Task { @MainActor [weak self] in self?.publish() }
    }

    /// A jump in the clock (a seek, a new track) re-sends the position;
    /// steady playback doesn't (the system runs its own clock from the rate).
    private func clockMoved(to time: Double) {
        let elapsed = playback.isPlaying ? Date().timeIntervalSince(reported.at) * Double(playback.rate) : 0
        if abs(time - (reported.time + elapsed)) > 1 { publishSoon() }
    }

    private func publish() {
        let center = MPNowPlayingInfoCenter.default()
        guard let url = playback.url else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        let time = playback.currentTime
        reported = (time, Date())
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: details?.title ?? url.deletingPathExtension().lastPathComponent,
            MPMediaItemPropertyPlaybackDuration: playback.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPNowPlayingInfoPropertyPlaybackRate: playback.isPlaying ? Double(playback.rate) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: (FileKind.of(path: url.path) == .video ? MPNowPlayingInfoMediaType.video : .audio).rawValue,
        ]
        if let artist = details?.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album = details?.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if let data = details?.artwork, let image = NSImage(data: data) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        center.nowPlayingInfo = info
        center.playbackState = playback.isPlaying ? .playing : .paused
    }
}

extension EnvironmentValues {
    /// Opens the next track in the place showing the audio player, when
    /// that place still has the previous one open (`AudioNowPlaying.step`).
    @Entry var followAudioTrack: ((_ from: String, _ to: String) -> Void)? = nil
}
