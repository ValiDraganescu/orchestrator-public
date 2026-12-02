import AVFoundation
import Combine
import Foundation
import OrchestratorCore

/// One audio or video file's `AVPlayer` and what the controls show about it.
/// Remembers where each file was left, so coming back to it resumes there
/// (this launch only). Video owns one per viewer and pauses on leaving;
/// audio shares one (`AudioNowPlaying`) that keeps playing.
///
/// The play position is published separately (`clock`, about 10 times a
/// second, and only while playing), so only the views that show the time
/// re-render as it moves.
@MainActor
final class MediaPlayback: ObservableObject {
    let player = AVPlayer()
    let clock = PlaybackClock()

    @Published private(set) var isPlaying = false
    @Published private(set) var duration: Double = 0
    @Published private(set) var failed = false
    @Published var loops = false {
        didSet { Self.loops = loops }
    }
    @Published var rate: Float = 1 {
        didSet {
            Self.rate = rate
            if isPlaying { player.rate = rate }
        }
    }
    @Published var volume: Float = 1 {
        didSet {
            player.volume = volume
            Self.volume = volume
        }
    }

    private(set) var url: URL?
    /// Called when a file plays to its end without looping (the audio
    /// player's auto-advance).
    var onFinished: (() -> Void)?
    /// Called with each new item before it plays (the audio player's
    /// visualizer tap).
    var prepareItem: ((AVPlayerItem) -> Void)?
    private var timeObserver: Any?
    private var playingObservation: NSKeyValueObservation?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    /// Play once the loading item is ready (an autoplayed selection).
    private var playsWhenReady = false

    /// Where each file was left, by path.
    private static var positions: [String: Double] = [:]
    /// Speed, volume and loop carry from file to file.
    private static var rate: Float = 1
    private static var volume: Float = 1
    private static var loops = false

    init() {
        rate = Self.rate
        volume = Self.volume
        loops = Self.loops
        player.volume = volume
        player.actionAtItemEnd = .pause
        playingObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            Task { @MainActor in self?.playingChanged(playing) }
        }
    }

    /// Loads `url` (again, when the file changed on disk: the position stays),
    /// and plays it once it's ready when `autoplay`.
    func load(_ url: URL, autoplay: Bool = false) {
        let resume = url == self.url ? currentTime : Self.positions[url.path] ?? 0
        if let current = self.url, current != url { Self.positions[current.path] = currentTime }
        self.url = url
        failed = false
        duration = 0
        playsWhenReady = autoplay
        let item = AVPlayerItem(url: url)
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            let seconds = item.duration.seconds
            Task { @MainActor in self?.itemStatusChanged(status, duration: seconds, resume: resume) }
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reachedEnd() }
        }
        prepareItem?(item)
        player.replaceCurrentItem(with: item)
        clock.time = resume
    }

    /// Leaving the file: pause and remember the position.
    func stop() {
        playsWhenReady = false
        if let url { Self.positions[url.path] = currentTime }
        player.pause()
    }

    func togglePlay() {
        if isPlaying {
            player.pause()
        } else {
            // From the end, start over.
            if duration > 0, currentTime >= duration - 0.05 { seek(to: 0) }
            player.playImmediately(atRate: rate)
        }
    }

    func seek(to seconds: Double) {
        let target = min(max(0, seconds), duration > 0 ? duration : seconds)
        clock.time = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(_ seconds: Double) {
        seek(to: currentTime + seconds)
    }

    var currentTime: Double {
        let time = player.currentTime().seconds
        return time.isFinite ? time : clock.time
    }

    // MARK: Observers

    private func itemStatusChanged(_ status: AVPlayerItem.Status, duration: Double, resume: Double) {
        switch status {
        case .readyToPlay:
            self.duration = duration.isFinite ? duration : 0
            if resume > 0, resume < self.duration - 0.5 {
                seek(to: resume)
            } else if playsWhenReady, resume > 0 {
                // Left at the end: an autoplay starts over.
                seek(to: 0)
            }
            if playsWhenReady {
                playsWhenReady = false
                player.playImmediately(atRate: rate)
            }
        case .failed:
            failed = true
            playsWhenReady = false
        default:
            break
        }
    }

    private func playingChanged(_ playing: Bool) {
        guard playing != isPlaying else { return }
        isPlaying = playing
        if playing {
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
                let seconds = time.seconds
                Task { @MainActor in self?.clock.time = seconds.isFinite ? seconds : 0 }
            }
        } else {
            if let timeObserver { player.removeTimeObserver(timeObserver) }
            timeObserver = nil
            clock.time = currentTime
        }
    }

    private func reachedEnd() {
        if loops {
            seek(to: 0)
            player.playImmediately(atRate: rate)
        } else {
            clock.time = duration
            onFinished?()
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }
}

/// The play position alone, so a moving playhead re-renders only what
/// observes it.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var time: Double = 0
}
