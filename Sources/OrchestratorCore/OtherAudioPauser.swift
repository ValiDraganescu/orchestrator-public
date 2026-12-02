import AppKit
import CoreAudio
import Foundation

/// Silence other audio around our own audio activity (narration playback,
/// dictation capture), in two layers:
///
/// 1. **Pause media players** — one Play/Pause media-key tap when a batch
///    opens, one when the last participant leaves. YouTube / Spotify /
///    Music / podcast apps honour the key, so you don't miss what they
///    were playing.
/// 2. **Mute everything else** — games, calls, anything that ignores the
///    key: a private, muting CoreAudio process tap over every process
///    except ours (`CATapDescription(stereoGlobalTapButExcludeProcesses:)`,
///    `muteBehavior = .muted`) exists for the batch's lifetime. Nothing
///    reads the tap; its only job is to keep those processes' audio off
///    the hardware. It is private to our process, so coreaudiod drops it
///    (unmuting everyone) if Orchestrator dies mid-batch.
///
/// Shared by the Narrator (playback batches) and the dictation controller
/// (listening sessions) so the two never double-toggle each other: a
/// narration that starts while dictation is still resuming joins the
/// same batch instead of tapping the key again.
///
/// Guard against the classic footgun: the media key is a TOGGLE, and when
/// no media app holds Now Playing, macOS routes it to Music — LAUNCHING
/// it (mediaremoted: "Destination app com.apple.Music not available …
/// command requested a launch"). So we only tap when a known media
/// player (`mediaKeyPlayers`) is actually running audio output (CoreAudio
/// process objects, attributed to their responsible app so a browser's
/// audio helper counts as the browser), and we only tap "resume" when the
/// open tap was ours. "Any process has output running" was the old test:
/// a game or a dev build that keeps its output unit warm passed it, the
/// tap launched Music, Music's launch/quit churned the default-device
/// aggregate and wedged our capture engine (2026-09-28).
/// `MRMediaRemote*` would be the precise answer, but macOS 15.4+ blanks
/// its now-playing state for unentitled apps.
///
/// Every CoreAudio call runs on `queue`, never the caller's thread — the
/// dictation controller enters from the main actor, and HAL calls can
/// block for seconds mid route-change. The serial queue keeps open/close
/// in order.
public enum OtherAudioPauser {
    private static let lock = NSLock()
    private static var activeCount = 0
    private static let queue = DispatchQueue(label: "orchestrator.other-audio", qos: .userInitiated)
    /// `queue`-only: true while the current batch's opening tap was sent.
    nonisolated(unsafe) private static var pausedByUs = false
    /// `queue`-only: the muting process tap of the open batch.
    nonisolated(unsafe) private static var muteTap: AudioObjectID?

    /// Join a batch. Returns true when the caller must later `exit`. On
    /// the 0→1 transition, pauses playing media players and mutes every
    /// other process.
    public static func enter(enabled: Bool, reason: String) -> Bool {
        guard enabled else { return false }
        lock.lock()
        let wasZero = activeCount == 0
        activeCount += 1
        lock.unlock()
        if wasZero {
            queue.async { openBatch(reason: reason) }
        }
        return true
    }

    /// Leave a batch; on the 1→0 transition, unmutes the other processes
    /// and taps Play/Pause again iff the opening tap was ours.
    public static func exit(entered: Bool, reason: String) {
        guard entered else { return }
        lock.lock()
        activeCount -= 1
        let nowZero = activeCount == 0
        lock.unlock()
        if nowZero {
            queue.async { closeBatch(reason: reason) }
        }
    }

    private static func openBatch(reason: String) {
        let player = mediaPlayerRunningOutput()
        pausedByUs = player != nil
        if let player {
            Log.info("OtherAudio: pausing \(player) for \(reason) (media-key tap)")
            MediaKey.pressPlayPause()
        } else {
            Log.info("OtherAudio: no media player is playing — no pause tap for \(reason)")
        }
        muteTap = createMuteTap(reason: reason)
    }

    private static func closeBatch(reason: String) {
        if let tap = muteTap {
            muteTap = nil
            let status = AudioHardwareDestroyProcessTap(tap)
            Log.info("OtherAudio: unmuted other apps after \(reason)\(status == noErr ? "" : " (destroy tap OSStatus \(status))")")
        }
        if pausedByUs {
            pausedByUs = false
            Log.info("OtherAudio: resuming other audio after \(reason) (media-key tap)")
            MediaKey.pressPlayPause()
        }
    }

    /// Mute every process but ours until the tap is destroyed. Needs our
    /// own process object to exclude — without it the tap would mute our
    /// narration too, so we skip muting instead.
    private static func createMuteTap(reason: String) -> AudioObjectID? {
        guard let me = processObject(for: getpid()) else {
            Log.info("OtherAudio: no CoreAudio process object for us — not muting other apps for \(reason)")
            return nil
        }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [me])
        description.name = "Orchestrator — mute others while \(reason)"
        description.isPrivate = true
        description.muteBehavior = .muted
        var tap = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr, tap != kAudioObjectUnknown else {
            Log.info("OtherAudio: muting other apps failed for \(reason) (OSStatus \(status))")
            return nil
        }
        Log.info("OtherAudio: muted other apps for \(reason)")
        return tap
    }

    private static func processObject(for pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var pid = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    /// Bundle-id prefixes of apps that answer the Play/Pause media key
    /// (browsers cover YouTube & co. via the Media Session API). A prefix
    /// also covers the app's web apps / PWAs (`com.google.Chrome.app.*`).
    static let mediaKeyPlayers: [String] = [
        "com.apple.Music", "com.apple.podcasts", "com.apple.TV",
        "com.apple.QuickTimePlayerX", "com.apple.Safari",
        "com.spotify.client", "com.tidal.desktop", "com.amazon.music",
        "com.deezer.deezer-desktop", "com.google.Chrome",
        "company.thebrowser.Browser", "company.thebrowser.dia",
        "org.mozilla.firefox", "com.brave.Browser", "com.microsoft.edgemac",
        "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "app.zen-browser.zen",
        "org.videolan.vlc", "com.colliderli.iina", "tv.plex.desktop",
    ]

    static func isMediaKeyPlayer(_ bundleID: String) -> Bool {
        mediaKeyPlayers.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
    }

    /// Bundle id of a known media player that currently has audio output
    /// running (`kAudioProcessPropertyIsRunningOutput`), or nil. Each
    /// playing process is attributed to its responsible app — Safari's
    /// audio runs in a WebKit GPU helper, Chrome's in a helper process —
    /// and our own helpers (the WKWebView GPU process) are skipped. A
    /// paused player that keeps its output unit warm still counts; that's
    /// the acceptable false positive (the tap then resumes it).
    public static func mediaPlayerRunningOutput() -> String? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return nil }
        let me = getpid()
        for id in ids where readUInt32(id, kAudioProcessPropertyIsRunningOutput) != 0 {
            let pid = Int32(bitPattern: readUInt32(id, kAudioProcessPropertyPID))
            let owner = responsiblePID(pid)
            guard pid != me, owner != me else { continue }
            let bundleID = NSRunningApplication(processIdentifier: owner)?.bundleIdentifier
                ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            if let bundleID, isMediaKeyPlayer(bundleID) { return bundleID }
        }
        return nil
    }

    private typealias ResponsibleFn = @convention(c) (Int32) -> Int32
    /// Private but long-stable libsystem symbol: which app a helper
    /// process belongs to.
    private static let responsibleFn: ResponsibleFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: ResponsibleFn.self)
    }()

    private static func responsiblePID(_ pid: Int32) -> Int32 {
        guard let fn = responsibleFn else { return pid }
        let owner = fn(pid)
        return owner > 0 ? owner : pid
    }

    private static func readUInt32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return 0 }
        return value
    }
}
