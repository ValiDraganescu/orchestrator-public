import BackgroundTasks
import SwiftUI
import UIKit

@main
struct OrchestratoriOSApp: App {
    @StateObject private var appState = AppState()
    // The REAL scene phase. Watching `appState.scenePhase` here was circular
    // (only handleScenePhase ever set it), so the auto-lock hooks never fired.
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Must be registered before launch finishes.
        BackgroundSync.register()
        WeatherNotifier.register()
        WeatherNotifier.schedule()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
                .environmentObject(appState.vaultVM)
                .onChange(of: scenePhase) { _, phase in
                    appState.handleScenePhase(phase)
                }
        }
    }
}

/// Cross-cutting state for the iOS app:
///   - `link`: the one `LinkClient` to the paired Mac (same Wi-Fi, or the
///     user's tailnet through `tailnet`; no server). Connected while paired;
///     reconnects on foreground.
///   - `tailnet`: Away from home, the embedded Tailscale node `link` dials
///     the Mac through when it isn't on the local network.
///   - `vaultVM`: shared `PasswordManagerViewModel` (vault state, CRUD),
///     syncing through the link.
///   - `alarmSync`: AlarmKit reconciler — answers the Mac's `alarm/apply`
///     and pulls `alarm/state` whenever the link comes up.
///   - `isPaired`: drives the pairing-vs-app top-level routing.
@MainActor
final class AppState: ObservableObject {
    @Published private(set) var isPaired: Bool
    @Published var scenePhase: ScenePhase = .active

    let vaultVM = PasswordManagerViewModel()
    let alarmSync = PhoneAlarmSync()
    let link = LinkClient()
    let tailnet = TailnetAccess()
    private var onlineTask: Task<Void, Never>?
    private var configTask: Task<Void, Never>?

    static weak var current: AppState?

    init() {
        let config = LinkPairingStorage.load(deviceName: UIDevice.current.name)
        isPaired = config != nil
        vaultVM.attachSync(link)
        alarmSync.attach(link: link)
        Self.current = self
        // Every time the link comes up: catch up on alarms and the vault.
        let events = link.onlineEvents
        onlineTask = Task { [weak self] in
            for await _ in events {
                guard let self else { return }
                await self.alarmSync.syncFromMac()
                await self.vaultVM.pullFromLink()
            }
        }
        // The Mac's tailnet address, whenever it tells us a new one, is
        // kept with the pairing for the next launch.
        let changes = link.configChanges
        configTask = Task {
            for await config in changes {
                LinkPairingStorage.save(config)
            }
        }
        let engine = tailnet.engine
        if let config {
            Task { [link] in
                await link.setRemoteRoute { remote in await engine.route(remote) }
                await link.connect(config)
            }
            BackgroundSync.schedule()
        }
    }

    /// Store a scanned pairing and connect. True once the Mac accepted the
    /// hello; on failure the pairing is dropped again so the user can rescan.
    func adoptPairing(_ config: LinkClient.Config) async -> Result<Void, LinkError> {
        let engine = tailnet.engine
        await link.setRemoteRoute { remote in await engine.route(remote) }
        guard LinkPairingStorage.save(config) else {
            return .failure(LinkError(code: "keychain", message: "Couldn't save the pairing to the Keychain. Try again."))
        }
        await link.connect(config)
        if await link.waitUntilOnline(timeout: 15) {
            isPaired = true
            BackgroundSync.schedule()
            return .success(())
        }
        let status = link.statusModel.status
        await link.disconnect()
        LinkPairingStorage.forget()
        if case .error(let message) = status {
            return .failure(LinkError(code: "refused", message: message))
        }
        return .failure(LinkError(code: "unreachable",
                                  message: "Couldn't reach the Mac. Make sure this iPhone is on the same Wi-Fi as the Mac and that Orchestrator may use the local network (Settings → Privacy & Security → Local Network)."))
    }

    /// "Forget Device": drop the pairing. The vault and alarms stay.
    func unpair() {
        LinkPairingStorage.forget()
        isPaired = false
        Task { await link.disconnect() }
    }

    /// Bridges SwiftUI's scenePhase into the shared VM's auto-lock hooks
    /// and reconnects the link on foreground.
    func handleScenePhase(_ phase: ScenePhase) {
        scenePhase = phase
        switch phase {
        case .background:
            vaultVM.handleAppDidResignActive()
            BackgroundSync.schedule()
            WeatherNotifier.schedule()
        case .active:
            vaultVM.handleAppDidBecomeActive()
            guard isPaired else { return }
            tailnet.becameActive()
            Task {
                if await link.connected {
                    await alarmSync.syncFromMac()
                } else {
                    await link.reconnectNow()
                }
            }
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    /// Background refresh: reach the Mac if it's on this network, pull the
    /// alarms, report back. Bounded by iOS's ~30s window.
    func backgroundSync() async -> Bool {
        guard isPaired else { return false }
        await link.reconnectNow()
        guard await link.waitUntilOnline(timeout: 20) else { return false }
        return await alarmSync.syncFromMac()
    }
}

/// `BGAppRefreshTask` that lets iOS wake the app now and then to sync
/// alarms with the Mac while the app is closed. iOS decides when (often
/// several times a day for an app in regular use); it only helps while the
/// phone is on the Mac's Wi-Fi.
enum BackgroundSync {
    static let identifier = "com.valentineos.orchestratoriOS.sync"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { return }
            schedule()
            let work = Task { @MainActor in
                let ok = await AppState.current?.backgroundSync() ?? false
                task.setTaskCompleted(success: ok)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Log.info("BackgroundSync: submit failed — \(error)")
        }
    }
}
