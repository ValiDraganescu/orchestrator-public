import AppKit
import Combine
import OrchestratorShared

/// The live wallpaper, seen from the app: starts and stops the helper
/// process (`FlowWallpaper`, in `Contents/Helpers` of the bundle), sends it
/// the Wallpaper tab's commands and publishes the state it answers with
/// (`WallpaperWire`).
///
/// The helper draws on desktop-level windows in a process of its own, so no
/// frame of it ever runs on this app's main thread, and a fault in a shader
/// can't take the terminals down. It lives exactly as long as the app wants
/// it: it follows this process (gone when the app quits or is replaced by
/// `make install`) and is started again on the next launch while
/// `enabled` is set.
@MainActor
public final class WallpaperController: ObservableObject {
    public static let shared = WallpaperController()

    public enum Phase: Equatable {
        case off
        /// Started, no state from it yet.
        case starting
        case running
        case failed(String)
    }

    @Published public private(set) var phase: Phase = .off
    /// What the helper last said; nil while it isn't running.
    @Published public private(set) var state: WallpaperWire.State?
    /// The user's switch (`wallpaperEnabled` in UserDefaults). Off until they turn it on.
    @Published public private(set) var enabled: Bool
    /// The standalone Flow Wallpaper app is installed or running on this Mac.
    @Published public private(set) var standalonePresent = false

    nonisolated static let enabledKey = "wallpaperEnabled"

    /// The helper's settings domain and the channel of its notifications: one per app flavour.
    public nonisolated static var channel: String { "com.orchestrator.wallpaper.\(AppSupportNamespace.name)" }

    /// `<Application Support>/<namespace>/Wallpaper`: saved scenes, desktop stills, the state file, the helper's log.
    public nonisolated static var home: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("Wallpaper", isDirectory: true)
    }

    /// The helper inside this app's bundle; nil in a build without one (`swift run`).
    public nonisolated static var helperExecutable: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/FlowWallpaper.app/Contents/MacOS/FlowWallpaper")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    static nonisolated var logFile: URL { home.appendingPathComponent("helper.log") }

    private var process: Process?
    /// We asked the running helper to stop (so its exit is not a failure).
    private var stopping = false
    private var booted = false
    private var watches: Set<AnyCancellable> = []

    private init() {
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    private var wanted: Bool { enabled && FeatureSettings.shared.isOn(.wallpaper) }

    /// Once per launch: listen for the helper's state, follow the feature
    /// switch, and start the wallpaper when it was left on.
    public func boot() {
        guard !booted else { return }
        booted = true
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(WallpaperWire.stateNote), object: Self.channel, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.readState() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.process?.terminate() }
        }
        FeatureSettings.shared.$disabled
            .map { !$0.contains(.wallpaper) }
            .removeDuplicates()
            .sink { [weak self] on in
                guard let self else { return }
                // (`disabled` is published before it is stored: read the new value, not the setting)
                if on, self.enabled { self.start() } else if !on { self.stop() }
            }
            .store(in: &watches)
    }

    public func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if wanted { start() } else { stop() }
    }

    /// Starts the helper again after it failed.
    public func retry() {
        guard wanted, process == nil else { return }
        phase = .off
        start()
    }

    private func start() {
        guard process == nil, phase != .starting else { return }
        guard let helper = Self.helperExecutable else {
            phase = .failed("This build has no wallpaper helper. It is part of the app bundle: build with make install or make lab.")
            return
        }
        phase = .starting
        let channel = Self.channel, home = Self.home
        Task.detached(priority: .userInitiated) {
            WallpaperImport.importStandaloneOnce(channel: channel, home: home)
            // (a state file left by the last run says nothing about this one)
            try? FileManager.default.removeItem(at: home.appendingPathComponent(WallpaperWire.stateFile))
            await MainActor.run { self.launch(helper) }
        }
    }

    private func launch(_ helper: URL) {
        guard wanted, process == nil else { phase = .off; return }
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.home, withIntermediateDirectories: true)
        fm.createFile(atPath: Self.logFile.path, contents: nil)
        let log = FileHandle(forWritingAtPath: Self.logFile.path)
        let p = Process()
        p.executableURL = helper
        var env = ProcessInfo.processInfo.environment
        env[WallpaperWire.channelEnv] = Self.channel
        env[WallpaperWire.homeEnv] = Self.home.path
        env[WallpaperWire.followParentEnv] = "1"
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = log ?? FileHandle.nullDevice
        p.standardError = log ?? FileHandle.nullDevice
        p.terminationHandler = { [weak self] ended in
            try? log?.close()
            Task { @MainActor in self?.ended(ended) }
        }
        do {
            try p.run()
            process = p
            stopping = false
        } catch {
            try? log?.close()
            phase = .failed("The wallpaper could not be started: \(error.localizedDescription)")
        }
    }

    private func stop() {
        guard let process else {
            if phase != .starting { phase = .off }
            return
        }
        stopping = true
        process.terminate()
    }

    private func ended(_ ended: Process) {
        guard process === ended else { return }
        process = nil
        state = nil
        let asked = stopping
        stopping = false
        if asked || ended.terminationStatus == 0 {
            phase = .off
            // (switched on again while the last one was still closing)
            if asked, wanted { start() }
        } else {
            let tail = LoggedProcess.tail(of: Self.logFile.path, lines: 3)
            phase = .failed("The wallpaper stopped by itself (status \(ended.terminationStatus))." + (tail.isEmpty ? "" : "\n" + tail))
        }
    }

    /// Asks the helper to do what a control stands for (`WallpaperWire.Control.id`).
    public func send(_ id: String, _ value: String = "") {
        guard process != nil else { return }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(WallpaperWire.commandNote), object: Self.channel,
            userInfo: ["id": id, "value": value], deliverImmediately: true)
    }

    public func setPaused(_ paused: Bool) { send(WallpaperWire.pause, paused ? "1" : "0") }

    private func readState() {
        guard let pid = process?.processIdentifier else { return }
        let file = Self.home.appendingPathComponent(WallpaperWire.stateFile)
        Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: file),
                  let read = try? JSONDecoder().decode(WallpaperWire.State.self, from: data), read.pid == pid else { return }
            await MainActor.run {
                guard self.process?.processIdentifier == pid else { return }
                if self.state != read { self.state = read }
                if self.phase != .running { self.phase = .running }
            }
        }
    }

    // MARK: The standalone app

    /// Looks whether the standalone Flow Wallpaper is on this Mac (off main).
    public func checkStandalone() {
        Task.detached(priority: .utility) {
            let present = WallpaperStandalone.isPresent
            await MainActor.run { if self.standalonePresent != present { self.standalonePresent = present } }
        }
    }

    /// Stops the standalone app and moves its login item to the Trash.
    public func retireStandalone() {
        let log = Self.home.appendingPathComponent("standalone.log").path
        Task.detached(priority: .userInitiated) {
            await WallpaperStandalone.retire(log: log)
            let present = WallpaperStandalone.isPresent
            await MainActor.run { self.standalonePresent = present }
        }
    }
}
