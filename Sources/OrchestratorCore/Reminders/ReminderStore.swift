import Foundation
import OrchestratorShared

/// Mac-side source of truth for reminders and the phone alarms they turn
/// into.
///
/// Persisted at `<App Support>/reminders.json`. `reminders` is what the
/// user asked for; `alerts` is the materialised list of concrete alarms
/// (`ReminderSchedule.desiredAlerts`) plus per-alarm delivery status. The
/// phone reconciles its AlarmKit alarms to the live alerts over the phone
/// link (`PhoneLinkHub`): `alarm/apply` pushed to a connected phone, and the
/// phone pulling `alarm/state` whenever it connects. `status` is what the
/// phone confirmed: `pending` / `scheduled` / `failed` / `cancelled`
/// (derived `elapsed`). A 60s timer re-materialises so occurrences rolling
/// into the horizon get their alarms, and pushes when anything changed.
@MainActor
public final class ReminderStore: ObservableObject {
    public static let shared = ReminderStore()

    public struct AlertRecord: Codable, Identifiable, Equatable {
        public var alert: ReminderAlert
        public var status: String
        public var lastError: String?
        public var deviceName: String?
        public var createdAt: String
        public var updatedAt: String
        /// Set once the Mac itself rang this alert (see `ReminderRinger`),
        /// so a relaunch never re-rings it. Additive optional.
        public var rung: Bool?
        public var id: String { alert.id }
        public var isLive: Bool { status != "cancelled" && status != "elapsed" }
    }

    @Published public private(set) var reminders: [Reminder] = []
    @Published public private(set) var alerts: [AlertRecord] = []
    private var revision = 0
    private weak var hub: PhoneLinkHub?
    private var timer: Timer?

    private init() { load() }

    /// Wire the phone link. Called once from `TerminalStore` init.
    public func attach(hub: PhoneLinkHub) {
        self.hub = hub
        startTimer()
        materialize()
        ReminderRinger.shared.start(store: self)
        Task { await deliver() }
    }

    // MARK: - Public API (control commands)

    public struct Outcome {
        public let reminder: Reminder
        /// Human-readable delivery verdict for the agent/user.
        public let message: String
    }

    public struct Fields {
        public var title: String?
        public var note: String??          // .some(nil) clears
        public var due: Date?
        public var recurrence: ReminderRecurrence??
        public var preAlerts: [Int]?
        public var completed: Bool?
        public init() {}
    }

    public func create(_ f: Fields) async throws -> Outcome {
        guard let title = f.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            throw ReminderError("title must not be empty")
        }
        guard let due = f.due else { throw ReminderError("due is required") }
        let rec = f.recurrence ?? nil
        if rec == nil, due <= Date().addingTimeInterval(30) {
            throw ReminderError("due must be in the future (got \(ReminderDates.localString(due)))")
        }
        let now = AlarmDates.string(Date())
        var r = Reminder(id: UUID().uuidString.lowercased(), title: title, note: nil,
                         dueAt: AlarmDates.string(due), recurrence: rec,
                         preAlerts: Self.normalise(f.preAlerts ?? [0]), completed: false,
                         completedThrough: nil, createdAt: now, updatedAt: now)
        if case .some(let n) = f.note { r.note = n?.trimmingCharacters(in: .whitespacesAndNewlines) }
        if r.isRepeating, ReminderSchedule.nextOccurrence(of: r, from: Date()) == nil {
            throw ReminderError("the recurrence has no future occurrence (check until/count)")
        }
        try Self.validate(r)
        reminders.append(r)
        return await commit(r)
    }

    public func update(id: String, _ f: Fields) async throws -> Outcome {
        guard var r = reminder(id) else { throw ReminderError("No reminder with id \(id).") }
        var scheduleChanged = false
        if let t = f.title?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard !t.isEmpty else { throw ReminderError("title must not be empty") }
            r.title = t; scheduleChanged = true
        }
        if case .some(let n) = f.note { r.note = n?.trimmingCharacters(in: .whitespacesAndNewlines); scheduleChanged = true }
        if let d = f.due { r.dueAt = AlarmDates.string(d); r.completedThrough = nil; scheduleChanged = true }
        if case .some(let rec) = f.recurrence { r.recurrence = rec; r.completedThrough = nil; scheduleChanged = true }
        if let p = f.preAlerts { r.preAlerts = Self.normalise(p); scheduleChanged = true }
        if let c = f.completed {
            if c { return try await complete(id: id) }
            r.completed = false; r.completedThrough = nil; scheduleChanged = true
        }
        if scheduleChanged, !r.completed, !r.isRepeating, let d = r.dueDate, d <= Date().addingTimeInterval(30) {
            throw ReminderError("due must be in the future (got \(ReminderDates.localString(d)))")
        }
        try Self.validate(r)
        r.updatedAt = AlarmDates.string(Date())
        replace(r)
        return await commit(r)
    }

    /// Non-repeating: done for good. Repeating: the occurrence in play is
    /// done; the series continues (and ends when no occurrence remains).
    public func complete(id: String) async throws -> Outcome {
        guard var r = reminder(id) else { throw ReminderError("No reminder with id \(id).") }
        guard !r.completed else { return Outcome(reminder: r, message: "Already completed.") }
        let now = Date()
        if r.isRepeating, let occ = ReminderSchedule.currentOccurrence(of: r, now: now) {
            r.completedThrough = AlarmDates.string(occ)
            if ReminderSchedule.nextOccurrence(of: r, from: now) == nil { r.completed = true }
        } else {
            r.completed = true
        }
        r.updatedAt = AlarmDates.string(now)
        replace(r)
        let out = await commit(r)
        let what = r.completed ? "Completed — no further occurrences." : "This occurrence is done; the next one is still scheduled."
        return Outcome(reminder: out.reminder, message: "\(what) \(out.message)")
    }

    public func delete(id: String) async throws -> Outcome {
        guard let r = reminder(id) else { throw ReminderError("No reminder with id \(id).") }
        reminders.removeAll { $0.id == id }
        let out = await commit(r)
        return Outcome(reminder: r, message: "Deleted. \(out.message)")
    }

    public func reminder(_ id: String) -> Reminder? { reminders.first { $0.id == id } }

    /// Reminders sorted by next occurrence (completed last).
    public func list(includeCompleted: Bool) -> [Reminder] {
        let now = Date()
        return reminders
            .filter { includeCompleted || !$0.completed }
            .sorted {
                let a = ReminderSchedule.nextOccurrence(of: $0, from: now) ?? .distantFuture
                let b = ReminderSchedule.nextOccurrence(of: $1, from: now) ?? .distantFuture
                return a < b
            }
    }

    /// Live (not cancelled / elapsed) alerts, soonest first.
    public func liveAlerts(for reminderID: String? = nil) -> [AlertRecord] {
        alerts.map(withDerivedStatus)
            .filter { $0.isLive && (reminderID == nil || $0.alert.reminderID == reminderID) }
            .sorted { ($0.alert.fireDate ?? .distantFuture) < ($1.alert.fireDate ?? .distantFuture) }
    }

    /// Alerts whose fire time has arrived within the last `grace` seconds
    /// and that the Mac hasn't rung yet. Marks them rung and returns them
    /// — the caller (`ReminderRinger`) does the ringing. Alerts older than
    /// the grace window (the app was closed when they fired) are marked
    /// rung silently: the phone handled those.
    public func takeAlertsDueForRinging(now: Date = Date(), grace: TimeInterval = 120) -> [ReminderAlert] {
        let (due, indices) = Self.dueForRinging(alerts, now: now, grace: grace)
        for i in indices { alerts[i].rung = true }
        if !indices.isEmpty { save() }
        return due
    }

    /// Pure core of `takeAlertsDueForRinging`: the alerts to ring now and
    /// the indices of every record to mark rung (including stale ones).
    nonisolated static func dueForRinging(_ records: [AlertRecord], now: Date, grace: TimeInterval) -> ([ReminderAlert], [Int]) {
        var due: [ReminderAlert] = []
        var mark: [Int] = []
        for (i, rec) in records.enumerated() {
            guard rec.rung != true, rec.status != "cancelled", let fire = rec.alert.fireDate, fire <= now else { continue }
            mark.append(i)
            if fire > now.addingTimeInterval(-grace) { due.append(rec.alert) }
        }
        return (due.sorted { ($0.fireDate ?? .distantPast) < ($1.fireDate ?? .distantPast) }, mark)
    }

    // MARK: - Link verbs (phone-initiated; answered for PhoneLinkHub)

    /// `alarm/state` → the desired state the phone should hold.
    public func stateReply() -> LinkJSON {
        (try? LinkJSON.encode(desiredState())) ?? .object(["error": .string("encode_failed")])
    }

    /// `alarm/report` → mark what the phone scheduled / failed.
    public func handleReport(_ body: LinkJSON?) -> LinkJSON {
        guard let body, let result = try? body.decode(AlarmApplyResult.self) else {
            return .object(["error": .string("bad_report")])
        }
        applyResult(result)
        return .object(["ok": .bool(true)])
    }

    // MARK: - Materialisation

    /// Diff the desired alerts against what we hold: add missing ones,
    /// cancel the ones no longer wanted, forget cancelled/elapsed ones
    /// that the server already knows about and are >1 day stale.
    @discardableResult
    func materialize(now: Date = Date()) -> Bool {
        let desired = ReminderSchedule.desiredAlerts(for: reminders, now: now)
        let desiredByID = Dictionary(desired.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let stamp = AlarmDates.string(now)
        var changed = false
        for i in alerts.indices {
            let rec = alerts[i]
            if let want = desiredByID[rec.alert.id] {
                if rec.status == "cancelled" || rec.alert != want {
                    alerts[i].alert = want
                    if rec.status == "cancelled" { alerts[i].status = "pending" }
                    alerts[i].updatedAt = stamp
                    changed = true
                }
            } else if rec.status != "cancelled", (rec.alert.fireDate ?? .distantPast) > now {
                alerts[i].status = "cancelled"
                alerts[i].updatedAt = stamp
                changed = true
            }
        }
        let have = Set(alerts.map(\.alert.id))
        for a in desired where !have.contains(a.id) {
            alerts.append(AlertRecord(alert: a, status: "pending", lastError: nil, deviceName: nil,
                                      createdAt: stamp, updatedAt: stamp))
            changed = true
        }
        // Forget dead alerts once they're a day old.
        let before = alerts.count
        alerts.removeAll { rec in
            guard let fire = rec.alert.fireDate else { return true }
            let dead = rec.status == "cancelled" || fire < now
            let stale = fire < now.addingTimeInterval(-86400)
                && (AlarmDates.parse(rec.updatedAt) ?? .distantPast) < now.addingTimeInterval(-86400)
            return dead && stale
        }
        if alerts.count != before { changed = true }
        if changed { revision += 1 }
        save()
        return changed
    }

    private func commit(_ r: Reminder) async -> Outcome {
        materialize()
        let message = await deliver()
        return Outcome(reminder: reminder(r.id) ?? r, message: message)
    }

    private func startTimer() {
        guard timer == nil else { return }
        let box = WeakStoreBox(self)
        let t = Timer(timeInterval: 60, repeats: true) { _ in
            Task { @MainActor in
                guard let store = box.store else { return }
                if store.materialize() { await store.deliver() }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: - Delivery (Mac-initiated)

    /// Push the desired alarms to every connected phone; one sentence the
    /// agent can relay.
    @discardableResult
    public func deliver() async -> String {
        guard let hub else {
            return "Saved. The phone link isn't running, so no phone was told."
        }
        guard hub.devices.contains(where: \.isConfirmed) else {
            return "Saved. No iPhone is paired yet — pair one in Settings → iPhone and it will get this alarm."
        }
        guard hub.hasConnectedPhone else {
            return "Saved. The iPhone isn't connected right now — it picks this alarm up the next time Orchestrator on the phone reaches this Mac (same Wi-Fi, app opened or refreshed in the background)."
        }
        let results = await hub.pushAlarms(desiredState())
        guard let result = results.first else {
            return "Saved. The iPhone didn't answer in time — it picks this alarm up on its next sync."
        }
        for r in results { applyResult(r) }
        if result.authorization != "authorized" {
            return "Delivered to \(result.deviceName), but AlarmKit access is \(result.authorization) — open Orchestrator on the phone and allow alarms."
        }
        if let f = result.failed.first {
            return "Phone (\(result.deviceName)) refused: \(f.error)"
        }
        return "Scheduled on \(result.deviceName) — it will ring at the set times."
    }

    // MARK: - Internals

    nonisolated static func normalise(_ offsets: [Int]) -> [Int] {
        let set = Set(offsets.filter { $0 >= 0 })
        return set.isEmpty ? [0] : set.sorted(by: >)
    }

    nonisolated static func validate(_ r: Reminder) throws {
        if let rec = r.recurrence {
            guard rec.interval >= 1 else { throw ReminderError("recurrence.interval must be ≥ 1") }
            if let c = rec.count, c < 1 { throw ReminderError("recurrence.count must be ≥ 1") }
            if let days = rec.daysOfWeek, days.contains(where: { !(1...7).contains($0) }) {
                throw ReminderError("recurrence.days_of_week entries must be 1 (Sunday) … 7 (Saturday)")
            }
        }
    }

    private func desiredState() -> AlarmStatePayload {
        let now = Date()
        let live = alerts.filter { $0.status != "cancelled" && ($0.alert.fireDate ?? .distantPast) > now }
        return AlarmStatePayload(alarms: live.map(\.alert.asPhoneAlarm), revision: revision)
    }

    private func applyResult(_ result: AlarmApplyResult) {
        let now = AlarmDates.string(Date())
        let failed = Dictionary(result.failed.map { ($0.id, $0.error) }, uniquingKeysWith: { a, _ in a })
        for i in alerts.indices where alerts[i].status != "cancelled" {
            let id = alerts[i].alert.id
            if result.scheduled.contains(id) {
                alerts[i].status = "scheduled"
                alerts[i].lastError = nil
                alerts[i].deviceName = result.deviceName
                alerts[i].updatedAt = now
            } else if let err = failed[id] {
                alerts[i].status = "failed"
                alerts[i].lastError = err
                alerts[i].deviceName = result.deviceName
                alerts[i].updatedAt = now
            }
        }
        save()
    }

    private func withDerivedStatus(_ r: AlertRecord) -> AlertRecord {
        var r = r
        if r.status != "cancelled", let d = r.alert.fireDate, d < Date() { r.status = "elapsed" }
        return r
    }

    private func replace(_ r: Reminder) {
        if let i = reminders.firstIndex(where: { $0.id == r.id }) { reminders[i] = r }
    }

    private struct Snapshot: Codable {
        var revision: Int; var reminders: [Reminder]; var alerts: [AlertRecord]
    }

    private static var appSupportDir: URL {
        URL(fileURLWithPath: LogPath.dir()).deletingLastPathComponent()
    }
    private static var fileURL: URL { appSupportDir.appendingPathComponent("reminders.json") }

    /// Set when the file existed but could not be decoded. Saving is then
    /// refused so a schema slip can never wipe the user's reminders; the
    /// unreadable file is copied aside for recovery.
    private var loadFailed = false

    private func load() {
        guard let data = try? Data(contentsOf: Self.fileURL) else { return }
        do {
            let snap = try JSONDecoder().decode(Snapshot.self, from: data)
            reminders = snap.reminders
            alerts = snap.alerts
            revision = snap.revision
        } catch {
            loadFailed = true
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let backup = Self.appSupportDir.appendingPathComponent("reminders.json.undecodable-\(stamp).json")
            try? data.write(to: backup)
            Log.info("ReminderStore: reminders.json failed to decode (\(error)) — copied to \(backup.lastPathComponent); saves disabled")
        }
    }

    private func save() {
        guard !loadFailed else { return }
        let snap = Snapshot(revision: revision, reminders: reminders, alerts: alerts)
        guard let data = try? JSONEncoder().encode(snap) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }
}

/// Sendable weak wrapper for the timer closure.
private final class WeakStoreBox: @unchecked Sendable {
    weak var store: ReminderStore?
    init(_ s: ReminderStore) { store = s }
}
