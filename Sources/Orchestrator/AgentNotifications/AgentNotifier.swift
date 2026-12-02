import AppKit
import OrchestratorCore
import UserNotifications

/// macOS notifications for Team agents, only when an agent waits on the
/// user (a question, a permission or plan-approval dialog, a turn that
/// ends asking something). A turn that just finishes never notifies: the
/// agent's tab badge shows that. Listens to
/// `AgentActivityChange` (posted by `TerminalSession.activity`), so the
/// notifier needs no per-session wiring. Clicking a notification brings
/// the app forward on that agent. Child agents (spawned by another
/// agent) never notify: they report to their parent agent, not the user.
///
/// One notification per agent (identifier = session id), and leaving the
/// state (the user answered, a new turn started) withdraws it from
/// Notification Center.
@MainActor
final class AgentNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AgentNotifier()

    static let needsInputKey = "notifyAgentNeedsInput"

    private weak var store: TerminalStore?
    private var observer: NSObjectProtocol?
    /// Sessions in `.needsInput` already notified for, so a reason change
    /// inside it doesn't re-alert.
    private var notified: Set<UUID> = []

    /// `UNUserNotificationCenter.current()` traps outside a real bundle
    /// (`swift run` / `make run`), so the notifier stays off there.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    }

    func start(store: TerminalStore) {
        guard observer == nil else { return }
        self.store = store
        UserDefaults.standard.register(defaults: [Self.needsInputKey: true])
        guard let center else { return }
        center.delegate = self
        // Agent notifications delivered before a relaunch are stale (the
        // agents' states reset on rehydrate), and older builds also
        // notified on "finished": take them out of Notification Center.
        center.getDeliveredNotifications { delivered in
            let stale = delivered.filter { $0.request.content.userInfo["sessionID"] != nil }.map(\.request.identifier)
            if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
        }
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if let error { Log.info("AgentNotifier: authorization error \(error)") }
            Log.info("AgentNotifier: authorization granted=\(granted)")
        }
        observer = NotificationCenter.default.addObserver(
            forName: AgentActivityChange.notification, object: nil, queue: .main
        ) { [weak self] note in
            guard let id = note.object as? UUID else { return }
            MainActor.assumeIsolated { self?.activityChanged(id) }
        }
    }

    private func activityChanged(_ id: UUID) {
        guard let center, let store, let session = store.findSession(id) else {
            notified.remove(id)
            return
        }
        guard case .needsInput(let reason) = session.activity else {
            if notified.remove(id) != nil {
                center.removeDeliveredNotifications(withIdentifiers: [id.uuidString])
            }
            return
        }
        guard notified.insert(id).inserted else { return }
        guard UserDefaults.standard.bool(forKey: Self.needsInputKey),
              !session.isChildAgent, !isOnScreen(session) else { return }

        let content = UNMutableNotificationContent()
        content.title = "\(session.displayTitle) needs you"
        content.body = Self.preview(session.lastTurnText, fallback: reason, preferQuestion: reason == "Asked you a question")
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        if let project = store.findRoot(session.projectID)?.displayTitle { content.subtitle = project }
        content.threadIdentifier = session.projectID.uuidString
        content.userInfo = ["sessionID": id.uuidString]
        center.add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil))
    }

    /// The user is already looking at this agent: app frontmost, and some
    /// window on the Projects tab with this terminal selected.
    private func isOnScreen(_ session: TerminalSession) -> Bool {
        guard NSApp.isActive else { return false }
        return WindowStates.shared.all.contains { Self.shows($0, session.id) }
    }

    private static func shows(_ state: AppState, _ id: UUID) -> Bool {
        state.currentTab == .projects && state.selectedSessionID == id
    }

    /// The closing paragraph of the turn (the question, usually), flattened
    /// to one line and capped for a banner.
    static func preview(_ text: String?, fallback: String, preferQuestion: Bool = false) -> String {
        guard let text else { return fallback }
        let paragraphs = text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") }
        let pick = preferQuestion ? (paragraphs.last { $0.contains("?") } ?? paragraphs.last) : paragraphs.last
        guard let pick else { return fallback }
        let flat = pick.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "**", with: "")
        return flat.count > 240 ? String(flat.prefix(239)) + "\u{2026}" : flat
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Banners show while the app is frontmost too — the agent is usually
    /// in another project or tab. `isOnScreen` already filtered the case
    /// where the user is looking at it.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        if let checkout = info[SecurityAlertDelivery.branchCheckoutKey] as? String {
            let project = (info[SecurityAlertDelivery.projectKey] as? String).flatMap(UUID.init(uuidString:))
            let brief = response.actionIdentifier == SecurityAlertDelivery.copyBriefAction ? info[SecurityAlertDelivery.branchBriefKey] as? String : nil
            await MainActor.run { SecurityWiring.revealBranch?(checkout, project, brief) }
            return
        }
        if let raw = info[SecurityAlertDelivery.outdatedProjectKey] as? String, let project = UUID(uuidString: raw) {
            await MainActor.run { SecurityWiring.revealOutdated?(project) }
            return
        }
        if let finding = info[SecurityAlertDelivery.findingKey] as? String {
            let project = (info[SecurityAlertDelivery.projectKey] as? String).flatMap(UUID.init(uuidString:))
            await MainActor.run { SecurityWiring.revealFinding?(finding, project) }
            return
        }
        guard let raw = response.notification.request.content.userInfo["sessionID"] as? String,
              let id = UUID(uuidString: raw) else { return }
        await MainActor.run { reveal(id) }
    }

    /// Bring the app forward on the agent's terminal: in the window
    /// already showing its project, else the most recently active window.
    private func reveal(_ id: UUID) {
        let windows = WindowStates.shared.all
        guard let store, let session = store.findSession(id),
              let appState = windows.first(where: { $0.selectedRootID == session.projectID }) ?? windows.first
        else { return }
        NSApp.activate(ignoringOtherApps: true)
        if let window = WindowStates.shared.window(for: appState) ?? NSApp.windows.first(where: { $0.canBecomeMain }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        appState.currentTab = .projects
        appState.selectRoot(session.projectID, store: store)
        appState.selectTerminalSession(id)
    }
}
