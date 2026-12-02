import AVFoundation
import Combine
import Foundation

/// Observable "the app is speaking right now" state + live playback level,
/// published for UI (the Assistant tab's orb). `Narrator`'s SpeakOperation
/// attaches the AVAudioPlayer when playback starts and detaches on finish
/// or abort — all on the main thread (playback is dispatched to main and
/// AVAudioPlayer delegate callbacks arrive there), so the @MainActor
/// isolation is a contract statement, not a hop.
@MainActor
public final class NarratorActivity: ObservableObject {
    public static let shared = NarratorActivity()

    @Published public private(set) var isSpeaking = false
    /// 0…1 perceptual playback level (metered average power, linearized).
    @Published public private(set) var level: Float = 0

    private weak var player: AVAudioPlayer?
    private var meterTimer: Timer?

    private init() {}

    func attach(_ p: AVAudioPlayer) {
        player = p
        isSpeaking = true
        meterTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            // Timer fires on the main run loop; assumeIsolated is safe.
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }

    func detach(_ p: AVAudioPlayer) {
        guard player === p || player == nil else { return }
        player = nil
        isSpeaking = false
        level = 0
        meterTimer?.invalidate()
        meterTimer = nil
    }

    private func tick() {
        guard let p = player, p.isPlaying else { return }
        p.updateMeters()
        let db = p.averagePower(forChannel: 0)
        // −50 dB floor → 0, 0 dB → 1, with a mild boost so normal speech
        // (~−20 dB average) reads around 0.6.
        let linear = max(0, (db + 50) / 50)
        level = min(1, linear * linear * 1.6)
    }
}
