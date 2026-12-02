import AlarmKit
import Foundation
import SwiftUI
import UIKit

/// Metadata attached to every Orchestrator alarm (AlarmKit requires a
/// concrete `AlarmMetadata`; we carry nothing extra — the title is in the
/// presentation).
struct OrchestratorAlarmMetadata: AlarmMetadata {}

/// Keeps this phone's AlarmKit alarms equal to the Mac's desired state
/// (one alarm per reminder occurrence × pre-alert — see `ReminderStore`).
///
/// Two entry points over the link, same reconcile:
///   - The Mac sends `alarm/apply {alarms, revision}` while we're connected
///     → reconcile → reply with an `AlarmApplyResult`.
///   - We pull `alarm/state` whenever the link comes up (launch, foreground,
///     background refresh) → reconcile → `alarm/report` so the Mac knows
///     what actually landed.
/// The last state is kept in UserDefaults so the list shows while the Mac
/// is out of reach.
@MainActor
final class PhoneAlarmSync: ObservableObject {
    @Published private(set) var alarms: [PhoneAlarm] = []
    @Published private(set) var authorization: String = PhoneAlarmSync.authorizationLabel()
    @Published private(set) var lastSync: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var revision = 0

    private var link: LinkClient?
    private static let stateKey = "OrchestratorPhoneAlarmState"
    private static let lastSyncKey = "OrchestratorPhoneAlarmLastSync"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.stateKey),
           let state = try? JSONDecoder().decode(AlarmStatePayload.self, from: data) {
            alarms = Self.upcoming(state.alarms)
            revision = state.revision
        }
        lastSync = UserDefaults.standard.object(forKey: Self.lastSyncKey) as? Date
    }

    func attach(link: LinkClient) {
        self.link = link
        Task {
            await link.setRequestHandler { [weak self] envelope in
                guard envelope.stream == LinkStream.alarm, envelope.type == AlarmVerb.apply else {
                    throw LinkError(code: "unknown_verb", message: "\(envelope.stream)/\(envelope.type)")
                }
                guard let state = try? envelope.payload?.decode(AlarmStatePayload.self) else {
                    throw LinkError(code: "invalid", message: "bad alarm state")
                }
                guard let self else { throw LinkError.notConnected }
                return try LinkJSON.encode(await self.reconcile(to: state))
            }
        }
    }

    // MARK: - Pull (phone-initiated)

    /// Ask the Mac for the desired state, apply it, report back. Safe to
    /// call often. False when the Mac couldn't be reached.
    @discardableResult
    func syncFromMac() async -> Bool {
        guard let link else { return false }
        do {
            let raw = try await link.request(LinkStream.alarm, AlarmVerb.state)
            let state = try raw.decode(AlarmStatePayload.self)
            let result = await reconcile(to: state)
            _ = try? await link.request(LinkStream.alarm, AlarmVerb.report, try LinkJSON.encode(result))
            lastError = nil
            return true
        } catch let error as LinkError where error == .notConnected {
            lastError = "Not connected to the Mac"
            return false
        } catch {
            lastError = error.localizedDescription
            Log.info("PhoneAlarmSync: sync failed — \(error)")
            return false
        }
    }

    // MARK: - Reconcile against AlarmKit

    func requestAuthorization() async {
        _ = try? await AlarmManager.shared.requestAuthorization()
        authorization = Self.authorizationLabel()
    }

    private func reconcile(to state: AlarmStatePayload) async -> AlarmApplyResult {
        let manager = AlarmManager.shared
        if manager.authorizationState == .notDetermined {
            _ = try? await manager.requestAuthorization()
        }
        authorization = Self.authorizationLabel()
        let deviceName = UIDevice.current.name
        revision = state.revision
        alarms = Self.upcoming(state.alarms)
        let now = Date()
        lastSync = now
        UserDefaults.standard.set(try? JSONEncoder().encode(state), forKey: Self.stateKey)
        UserDefaults.standard.set(now, forKey: Self.lastSyncKey)

        guard manager.authorizationState == .authorized else {
            return AlarmApplyResult(scheduled: [], failed: state.alarms.map {
                AlarmFailure(id: $0.id, error: "AlarmKit not authorized (\(authorization))")
            }, authorization: authorization, deviceName: deviceName, revision: state.revision)
        }

        let existing: [UUID: Alarm] = Dictionary(
            uniqueKeysWithValues: ((try? manager.alarms) ?? []).map { ($0.id, $0) })
        let desiredIDs = Set(state.alarms.compactMap { UUID(uuidString: $0.id) })

        // Every AlarmKit alarm in this app is ours: anything not desired goes.
        for (id, _) in existing where !desiredIDs.contains(id) {
            try? manager.cancel(id: id)
        }

        var scheduled: [String] = []
        var failed: [AlarmFailure] = []
        for alarm in state.alarms {
            guard let uuid = UUID(uuidString: alarm.id) else {
                failed.append(AlarmFailure(id: alarm.id, error: "id is not a UUID")); continue
            }
            guard let date = alarm.fireDate else {
                failed.append(AlarmFailure(id: alarm.id, error: "bad fire_at")); continue
            }
            if existing[uuid] != nil {
                scheduled.append(alarm.id); continue
            }
            guard date > Date() else {
                failed.append(AlarmFailure(id: alarm.id, error: "fire time already passed")); continue
            }
            do {
                try await Self.schedule(uuid: uuid, title: alarm.title, at: date)
                scheduled.append(alarm.id)
            } catch {
                failed.append(AlarmFailure(id: alarm.id, error: "\(error)"))
                Log.info("PhoneAlarmSync: schedule \(alarm.title) failed — \(error)")
            }
        }
        return AlarmApplyResult(scheduled: scheduled, failed: failed, authorization: authorization,
                                deviceName: deviceName, revision: state.revision)
    }

    private static func upcoming(_ alarms: [PhoneAlarm]) -> [PhoneAlarm] {
        alarms.sorted { ($0.fireDate ?? .distantFuture) < ($1.fireDate ?? .distantFuture) }
    }

    private static func schedule(uuid: UUID, title: String, at date: Date) async throws {
        let stop = AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.fill")
        let alert = AlarmPresentation.Alert(
            title: LocalizedStringResource(stringLiteral: title),
            stopButton: stop
        )
        let attributes = AlarmAttributes<OrchestratorAlarmMetadata>(
            presentation: AlarmPresentation(alert: alert),
            metadata: OrchestratorAlarmMetadata(),
            tintColor: Color.orange
        )
        let configuration = AlarmManager.AlarmConfiguration<OrchestratorAlarmMetadata>(
            schedule: .fixed(date),
            attributes: attributes,
            sound: .default
        )
        _ = try await AlarmManager.shared.schedule(id: uuid, configuration: configuration)
    }

    private static func authorizationLabel() -> String {
        switch AlarmManager.shared.authorizationState {
        case .authorized: return "authorized"
        case .denied: return "denied"
        case .notDetermined: return "not_determined"
        @unknown default: return "unavailable"
        }
    }
}
