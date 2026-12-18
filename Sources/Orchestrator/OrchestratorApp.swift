import AppKit
import Combine
import Darwin
import SwiftUI
import OrchestratorCore
import OrchestratorTailnet
import OrchestratorDatabases
import OrchestratorPasswordManager
import OrchestratorProjectDocs
import OrchestratorPullRequests
import OrchestratorShared
import OrchestratorUI

/// Promotes the process to a regular GUI app (Dock presence, key-window
/// eligibility) and, run unbundled, forces activation on launch. Without this,
/// `swift run Orchestrator` boots as an accessory/CLI-style process — the
/// window appears but never becomes key, so keystrokes route into whichever
/// app *was* active.
final class OrchestratorAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        // System, Light or Dark (View → Appearance, `AppAppearance`).
        AppAppearance.apply()
        // Only unbundled (`swift run`): a bundled app is brought forward by
        // Launch Services when the user opens it, and one opened behind
        // (`open -g`, the Lab from an agent) must stay there. Activating
        // here took the user's front app away mid-game (2026-12-18).
        if !Bundle.main.bundlePath.hasSuffix(".app") { NSApp.activate(ignoringOtherApps: true) }
    }

    /// Open With ▸ Orchestrator, a drop on the Dock icon, `open -a`: each
    /// file opens like a scratch in the active window (`ExternalFileOpens`).
    func application(_ application: NSApplication, open urls: [URL]) {
        ExternalFileOpens.shared.open(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct OrchestratorApp: App {
    @NSApplicationDelegateAdaptor(OrchestratorAppDelegate.self) private var appDelegate
    /// Real terminal-tree store from `OrchestratorCore`, backed by
    /// `~/Library/Application Support/Orchestrator/state.json`.
    @StateObject private var store = TerminalStore()
    /// Real password vault from `OrchestratorPasswordManager`, backed by
    /// `~/Library/Application Support/Orchestrator/vault/`.
    @StateObject private var passwordVM = PasswordManagerViewModel()
    /// Subagent store. One shared instance per app, injected as an
    /// environment object so detail views and sidebar sections observe
    /// the same `objectWillChange` stream when files are added / removed.
    @StateObject private var subagentStore = SubagentStore()
    /// Per-project run-config store. One shared instance per app; detail
    /// views and sidebar rows observe `objectWillChange` so external edits
    /// (kqueue watcher) refresh the list.
    @StateObject private var runConfigStore = RunConfigStore()
    /// In-memory channel broker (presence + unread + transcript). Renders
    /// Team rows / channel pane. Populated live by the `controlServer`
    /// below. Injected so `runningAgentIDs` / `unreadCount(for:)` /
    /// `transcript(for:)` are reachable as `@EnvironmentObject` from the
    /// Team rows and the channel pane.
    @StateObject private var broker = Broker()

    /// Pull Requests tab — reviews, findings, reviewer sessions (one per
    /// app, all projects). `configure(terminals:)` in `onAppear`.
    @StateObject private var pullRequestStore = PullRequestStore(databasePath: PullRequestStore.defaultDatabasePath)
    /// The Databases tool window (`OrchestratorDatabases`).
    @StateObject private var databaseStore = DatabaseExplorerStore.live()
    /// The Features and Knowledge tool windows (`OrchestratorProjectDocs`): where each
    /// project's docs are, their auto-commit, the page server's roots.
    @StateObject private var projectDocsStore = ProjectDocsWiring.store
    /// The Project tree tool window: which projects name a `tree` module, and the last tree read.
    @StateObject private var projectTreeStore = ProjectDocsWiring.treeStore
    /// Which agent tab shows the homework check's book (`HomeworkTabSymbol`).
    @StateObject private var homeworkTabs = ProjectDocsWiring.homeworkTabs
    /// CVE Watch — the one `SecurityStore` (`SecurityWiring.store`), for the
    /// Security tab, Project ▸ Security, the badges and Settings → Security.
    @StateObject private var securityStore = SecurityWiring.store!
    /// The AF_UNIX control plane. Boots on first `.onAppear` after
    /// `store.load()`, gated by a peer-probe so a second instance of the
    /// app isn't silently kicked off its own sockets. The `Listener`
    /// `unlink`s before bind (see `ControlServer.swift`), so a second
    /// instance would otherwise happily steal the first's sockets.
    @State private var controlServer: ControlServer?

    var body: some Scene {
        WindowGroup("Orchestrator") {
            // Each window owns its `AppState` (tab, project, sheets), so
            // two windows can show different projects.
            // The minimum comes from `MinimumSizeBoundary`, never from
            // measuring the content (OrchestratorUI/ScreenVisibility.swift).
            MinimumSizeBoundary(minWidth: 900, minHeight: 600) {
                OrchestratorWindow(boot: bootOnce)
                    .environmentObject(store)
                    .environmentObject(passwordVM)
                    .environmentObject(VaultShares.shared)
                    .environmentObject(subagentStore)
                    .environmentObject(runConfigStore)
                    .environmentObject(broker)
                    .environmentObject(pullRequestStore)
                    .environmentObject(securityStore)
                    .environmentObject(databaseStore)
                    .environmentObject(projectDocsStore)
                    .environmentObject(projectTreeStore)
                    .environmentObject(homeworkTabs)
                    .appTextScale()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            // File menu — global state-recovery only. The per-project
            // actions (re-initialize included) are the Project menu below.
            CommandGroup(after: .newItem) {
                // Swap a previous timestamped backup back into place when
                // state.json got corrupted or a migration went bad. The
                // current state is backed up first so the restore is
                // reversible. 
                Button("Restore from Backup\u{2026}") {
                    restoreFromBackup()
                }
                .disabled(Persistence.listBackups().isEmpty)
            }

            // Project / View / Edit items that act on the key window.
            WindowCommands(store: store)

            CommandGroup(replacing: .help) {
                Button("Welcome to Orchestrator\u{2026}") { WelcomeTour.shared.show() }
            }
        }

        // Cmd-, opens this Scene automatically on macOS. The four tabs read
        // the same UserDefaults / Keychain state the app does, so flips
        // here propagate to the app the next time the app runs (and vice versa).
        Settings {
            SettingsView()
                .environmentObject(store)
                .environmentObject(passwordVM)
                .environmentObject(VaultShares.shared)
                .environmentObject(securityStore)
                .environmentObject(pullRequestStore)
                .environmentObject(databaseStore)
                .environmentObject(projectDocsStore)
                .environmentObject(projectTreeStore)
                .environmentObject(homeworkTabs)
                .appTextScale()
        }
    }

    /// Keeps the Security feeds in step with Settings ▸ Features.
    @MainActor private static var featureWatchStorage: AnyCancellable?
    private var featureWatch: AnyCancellable? {
        get { Self.featureWatchStorage }
        nonmutating set { Self.featureWatchStorage = newValue }
    }

    /// Set by the first window's `bootOnce`; later windows skip it.
    @MainActor private static var booted = false

    /// App-wide launch work, run by the first window that appears
    /// (`OrchestratorWindow` calls it before binding its `AppState`).
    /// Later windows (File ▸ New Window) only bind their own state.
    @MainActor
    private func bootOnce() {
        guard !Self.booted else { return }
        Self.booted = true
        // Rehydrate roots + sessions (paused) before any view
        // binds to `store.roots`.
        store.load()
        // Watch state.json for external mutations. Wired after
        // load() so the initial tree is in place before any
        // reload fires. Self-writes (our own save) are
        // suppressed inside reload() via a 750ms window.
        store.startWatching()
        // The Mac's vault syncs through the phone link's hub store
        // in-process (the phone syncs against the same store over
        // the network), then the hub starts listening for paired
        // phones.
        PhoneLinkHub.shared.vaultChannel.macHasVault = { PasswordManagerViewModel.localVaultExists }
        passwordVM.attachSync(PhoneLinkHub.shared.vaultChannel)
        PhoneLinkHub.shared.start()
        // Away from home: the embedded Tailscale node, if the user turned it on.
        PhoneLinkRemote.shared.start()
        pullRequestStore.configure(terminals: store, broker: broker)
        DatabaseWiring.configure(databaseStore, terminals: store)
        databaseStore.resumeCaptures()
        // Security's feeds run only while the feature is on; switching it
        // on later boots them then (`boot` does nothing the second time).
        featureWatch = FeatureSettings.shared.$disabled.sink { [store] disabled in
            if !disabled.contains(.security) { SecurityWiring.boot(terminals: store) }
        }
        // The live wallpaper: started again here when it was left on.
        WallpaperController.shared.boot()
        // The launcher's hotkeys (⌘Space, the window layouts).
        LauncherController.shared.start()
        TerminalFileLinkReveal.install(on: store)
        // A notification click lands on the finding (Project ▸ Security, or
        // the Security tab's This Mac scope) in the window on that project.
        SecurityWiring.revealFinding = { [store] findingID, projectID in
            SecurityReveal.revealFromAnywhere(findingID: findingID, projectID: projectID, terminals: store)
        }
        SecurityWiring.revealBranch = { [store] checkout, projectID, brief in
            SecurityReveal.revealBranchFromAnywhere(checkout: checkout, projectID: projectID, brief: brief, terminals: store)
        }
        SecurityWiring.revealOutdated = { [store] projectID in
            SecurityReveal.revealOutdatedFromAnywhere(projectID: projectID, terminals: store)
        }
        let envSetIDs = store.allEnvSetIDs
        Task.detached(priority: .utility) { EnvSetVault.warm(envSetIDs) }
        // Default skills added or changed by an app update reach every
        // open project here, off-main (a worktree gets them when an
        // agent starts in it).
        DefaultSkillsSync.syncInBackground(projectRoots: store.roots.map(\.cwd))
        VaultEnvLinkSync.shared.start(store: store, passwordVM: passwordVM, shares: VaultShares.shared)
        registerDoctorChecks()
        startInputLagMonitor()
        AppTextScale.installShortcuts()
        AgentNotifier.shared.start(store: store)
        bootControlServerIfPossible()
        // Account state for the project rows' profile badges.
        ClaudeProfileStore.shared.refreshStatuses()
        // Floating dictation/speech bubble — app-wide, must
        // not depend on any tab's view lifecycle.
        VoiceHUD.shared.start()
        warmLibraryCaches()
    }

    /// Kick off background snapshot refreshes for every rehydrated
    /// project after launch. Each store keeps its own `@Published`
    /// snapshot keyed by projectPath; the sidebar reads via
    /// `snapshot(forProjectPath:)` (constant-time dict lookup) so the
    /// first switch into a project lands with data already cached
    /// instead of triggering a synchronous filesystem walk.
    @MainActor
    private func warmLibraryCaches() {
        for root in store.roots {
            let path = root.cwd
            Task { @MainActor in await subagentStore.refresh(forProjectPath: path) }
            Task { @MainActor in await runConfigStore.refresh(forProjectPath: path) }
        }
    }

    // MARK: - File menu actions (state-level recovery)
    //
    // Per-project re-init / force-init live on the project context menu
    // (`ProjectsSidebar.RootRow`). The File menu only carries actions
    // that operate on the global `state.json` itself.

    /// Pick a timestamped state backup and swap it in for the current
    /// `state.json`. ≤3 backups → NSAlert with one button per backup; more
    /// → NSOpenPanel pointed at the state directory.
    @MainActor
    private func restoreFromBackup() {
        let backups = Persistence.listBackups()
        guard !backups.isEmpty else { return }

        if backups.count <= 3 {
            let alert = NSAlert()
            alert.messageText = "Restore Orchestrator state"
            alert.informativeText = "Pick a backup to restore. The current state.json will be backed up first, so you can undo this."
            alert.alertStyle = .informational
            for url in backups {
                alert.addButton(withTitle: backupLabel(for: url))
            }
            alert.addButton(withTitle: "Cancel")

            let response = alert.runModal()
            let firstButtonRaw = NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            let chosenIndex = response.rawValue - firstButtonRaw
            guard chosenIndex >= 0, chosenIndex < backups.count else { return }
            performRestore(from: backups[chosenIndex])
        } else {
            let panel = NSOpenPanel()
            panel.title = "Pick an Orchestrator state backup"
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.directoryURL = Persistence.stateDirectory
            panel.allowedContentTypes = []
            panel.begin { response in
                guard response == .OK, let url = panel.urls.first else { return }
                Task { @MainActor in performRestore(from: url) }
            }
        }
    }

    @MainActor
    private func performRestore(from url: URL) {
        do {
            let preBackup = try Persistence.restore(from: url)
            let alert = NSAlert()
            alert.messageText = "Backup restored"
            var info = "state.json has been replaced with the contents of:\n\(url.path)"
            if let preBackup {
                info += "\n\nYour previous state.json was backed up to:\n\(preBackup)"
            }
            info += "\n\nQuit and relaunch Orchestrator to load the restored state."
            alert.informativeText = info
            alert.alertStyle = .informational
            alert.addButton(withTitle: "Quit Now")
            alert.addButton(withTitle: "Later")
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                NSApp.terminate(nil)
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Restore failed"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
        }
    }

    private func backupLabel(for url: URL) -> String {
        var name = url.lastPathComponent
        if name.hasPrefix("state.json.backup-") {
            name = String(name.dropFirst("state.json.backup-".count))
        }
        if name.hasSuffix(".json") {
            name = String(name.dropLast(".json".count))
        }
        return name
    }

    /// Probe every rehydrated project's socket BEFORE binding our own
    /// listener. If any of them answer a `list_agents` round-trip, a
    /// peer Orchestrator instance is alive — surface an alert
    /// and skip ControlServer start so we don't yank the socket file
    /// out from under it. (`Listener.start` unlinks before bind, so we
    /// can't rely on EADDRINUSE for collision detection.)
    @MainActor
    /// Always-on input-lag recorder (`logs/input-lag.log`). The context
    /// string lands on each minute's summary line so lag can be read
    /// against how many agents were working at the time.
    private func startInputLagMonitor() {
        InputLagMonitor.shared.contextProvider = { [weak store = store] in
            guard let store else { return "" }
            var running = 0, working = 0
            func walk(_ list: [TerminalSession]) {
                for s in list {
                    if s.isRunning { running += 1 }
                    if case .working = s.activity { working += 1 }
                    if case .background = s.activity { working += 1 }
                    walk(s.children)
                }
            }
            for root in store.roots { walk(root.children) }
            for home in store.appHomeRoots { walk(home.children) }
            let tab = WindowStates.shared.active?.currentTab.rawValue ?? "-"
            return "tab=\(tab) terminals=\(running) working=\(working)"
        }
        InputLagMonitor.shared.start()
    }

    /// The doctor's check catalogue, with the two things only the app can
    /// answer: which control sockets exist and how the phone link is doing.
    private func registerDoctorChecks() {
        let store = self.store
        let host = DoctorHost(
            controlSocketPaths: {
                await MainActor.run {
                    var paths = store.roots.map(\.controlSocketPath)
                    paths += store.appHomeRoots.map(\.controlSocketPath)
                    return paths
                }
            },
            phoneLink: {
                await MainActor.run {
                    let hub = PhoneLinkHub.shared
                    let paired = hub.devices.filter(\.isConfirmed)
                    let listener: String
                    var listening = false
                    switch hub.listenerState {
                    case .listening(let port): listener = "listening on port \(port)"; listening = true
                    case .starting: listener = "starting"
                    case .off(let why): listener = why
                    case .failed(let why): listener = "listener failed: \(why)"
                    }
                    return DoctorHost.PhoneLinkSnapshot(
                        listener: listener, isListening: listening, paired: paired.map(\.name),
                        connected: paired.filter { hub.connectedDeviceIDs.contains($0.id) }.map(\.name),
                        lastSeen: paired.compactMap(\.lastSeenAt).max())
                }
            }
        )
        Task { await DoctorRegistry.shared.register(DoctorChecks.all(host: host) + SecurityWiring.doctorChecks()) }
    }

    private func bootControlServerIfPossible() {
        guard controlServer == nil else { return }
        // Snapshot socket paths on the main actor before handing them off
        // to the nonisolated probe — `RootProject` is @MainActor isolated.
        var socketPaths = store.roots.prefix(8).map(\.controlSocketPath)
        // The assistant root lives outside `roots` but owns a socket too.
        socketPaths += store.appHomeRoots.map(\.controlSocketPath)
        if let conflicting = Self.detectRunningPeer(socketPaths: socketPaths) {
            Self.surfacePeerAlert(socketPath: conflicting)
            return
        }
        let server = ControlServer(
            store: store,
            subagentStore: subagentStore,
            runConfigStore: runConfigStore,
            broker: broker
        )
        server.passwordHandlers = PasswordControlHandlers.make(passwordVM: passwordVM)
        server.pullRequestHandlers = PullRequestControlHandlers.make(store: pullRequestStore)
        server.securityHandlers = SecurityWiring.makeHandlers(store: store)
        server.databaseHandlers = DatabaseWiring.makeHandlers(databaseStore, terminals: store, server: server)
        server.projectDocsHandlers = ProjectDocsWiring.makeHandlers(terminals: store, server: server)
        WorktreeControlWiring.install(on: server, store: store)
        server.youTubeDownloadHandler = { req in
            try await YouTubeDownloadCommands.handle(req)
        }
        server.doctorHandler = { req in
            let feature = req.args?["feature"]?.string
            let report = await DoctorRegistry.shared.run(only: feature)
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(report)
            return try JSONDecoder().decode(AnyCodable.self, from: data)
        }
        server.start()
        controlServer = server
        pullRequestStore.attachControlPlane(server)
        SecurityWiring.attachControlPlane(server)
    }

    /// Send a `list_agents` request to each project's known socket. If
    /// any answer with `ok: true`, return the path of the first peer
    /// found. Probes are sequential (one per root, ≤750ms each) so a
    /// long-dead socket file doesn't stall startup behind a series of
    /// timeouts. The caller caps at 8 paths so a user with a long
    /// project list doesn't wait 6+ seconds for an alert.
    nonisolated private static func detectRunningPeer(socketPaths: [String]) -> String? {
        for path in socketPaths {
            if probePeerAlive(socketPath: path) {
                return path
            }
        }
        return nil
    }

    /// One-shot synchronous probe. Returns true iff a peer accepts a
    /// connection AND responds OK to `list_agents` within 750ms. A
    /// stale socket file with no listener fails the connect; a wedged
    /// or dead peer fails the recv timeout.
    nonisolated private static func probePeerAlive(socketPath: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < maxLen else { return false }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cptr in
                for (i, b) in bytes.enumerated() { cptr[i] = CChar(bitPattern: b) }
                cptr[bytes.count] = 0
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, size)
            }
        }
        if rc != 0 { return false }

        var tv = timeval(tv_sec: 0, tv_usec: 750_000)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let reqID = UUID().uuidString
        let req = Request(id: reqID, cmd: "list_agents", args: nil)
        guard var data = try? JSONEncoder().encode(req) else { return false }
        data.append(0x0A)
        let sent: Int = data.withUnsafeBytes { raw in
            var remaining = raw.count
            var ptr = raw.baseAddress!
            while remaining > 0 {
                let n = Darwin.send(fd, ptr, remaining, 0)
                if n <= 0 { return raw.count - remaining }
                remaining -= n
                ptr = ptr.advanced(by: n)
            }
            return raw.count
        }
        if sent != data.count { return false }

        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(0.75)
        while Date() < deadline {
            let n = chunk.withUnsafeMutableBufferPointer { ptr -> Int in
                Darwin.recv(fd, ptr.baseAddress, ptr.count, 0)
            }
            if n <= 0 { return false }
            buf.append(chunk, count: n)
            while let nl = buf.firstIndex(of: 0x0A) {
                let line = buf.subdata(in: buf.startIndex..<nl)
                buf.removeSubrange(buf.startIndex...nl)
                if let resp = try? JSONDecoder().decode(Response.self, from: line),
                   resp.id == reqID, resp.ok {
                    return true
                }
            }
        }
        return false
    }

    @MainActor
    private static func surfacePeerAlert(socketPath: String) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Another Orchestrator is already running"
        alert.informativeText = """
            A peer Orchestrator instance is answering on \(socketPath).

            Two instances can't share the same on-disk state and per-project \
            sockets. Quit the other instance first, then relaunch Orchestrator.

            This instance's control plane (orc CLI, MCP tools, channel \
            messaging, narration) is OFF for this session.
            """
        alert.addButton(withTitle: "OK")
        _ = alert.runModal()
    }
}
