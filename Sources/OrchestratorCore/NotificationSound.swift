import AppKit
import Foundation

/// Plays short chimes in reaction to channel events:
///   • `playJobDone()` — a subagent returns a `result` message.
///   • `playTaskAssigned()` — a templated `task` message is dispatched.
///
/// Sounds are loaded lazily on first use and kept alive for reuse —
/// `NSSound.play()` is non-blocking and returns immediately, so re-triggering
/// while the previous play is still in flight just restarts it.
///
/// Resource lookup: `Bundle.main` finds the file when running from the
/// installed `.app` (see Makefile — `make app` / `make app-v2` copy it into
/// `Contents/Resources/`). `Bundle.module` finds it for `swift run` (the
/// resources are declared on `OrchestratorCore`). The filesystem walk is
/// a defensive last-resort fallback for the Core source tree.
public enum NotificationSound {
    private static let jobDone: NSSound? = load("jobs-done")
    private static let taskAssigned: NSSound? = load("work-work")

    /// User-controlled mute for the channel-event chimes. Persisted in
    /// `UserDefaults.standard` so the toggle survives app restarts.
    private static let mutedKey = "notificationSoundMuted"

    public static var muted: Bool {
        get { UserDefaults.standard.bool(forKey: mutedKey) }
        set { UserDefaults.standard.set(newValue, forKey: mutedKey) }
    }

    public static func playJobDone() { play(jobDone) }
    public static func playTaskAssigned() { play(taskAssigned) }

    private static func load(_ name: String) -> NSSound? {
        let ext = "mp3"
        if let u = Bundle.main.url(forResource: name, withExtension: ext) {
            return NSSound(contentsOf: u, byReference: true)
        }
        if let u = Bundle.coreResources.url(forResource: name, withExtension: ext) {
            return NSSound(contentsOf: u, byReference: true)
        }
        // Defensive fallback: walk up from the executable looking for the
        // Core source tree's resource. Hits in unusual dev configurations
        // where Bundle.module isn't resolvable.
        if let exec = Bundle.main.executablePath {
            var dir = URL(fileURLWithPath: exec).deletingLastPathComponent()
            for _ in 0..<6 {
                for relative in [
                    "Sources/OrchestratorCore/Resources/\(name).\(ext)",
                    "Sources/Orchestrator/Resources/\(name).\(ext)",
                ] {
                    let candidate = dir.appendingPathComponent(relative)
                    if FileManager.default.fileExists(atPath: candidate.path) {
                        return NSSound(contentsOf: candidate, byReference: true)
                    }
                }
                dir = dir.deletingLastPathComponent()
            }
        }
        return nil
    }

    private static func play(_ sound: NSSound?) {
        guard !muted, let sound else { return }
        if sound.isPlaying { sound.stop() }
        sound.play()
    }
}
