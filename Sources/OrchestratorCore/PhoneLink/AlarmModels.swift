import Foundation

// Mac ↔ iPhone wire types for phone alarms (AlarmKit on iOS). Linked into
// BOTH apps by file reference (see OrchestratoriOS/project.yml), so keep
// this file platform-agnostic.
//
// Protocol (the `alarm` stream of the link):
//   Mac   → phone `apply  AlarmStatePayload` → `AlarmApplyResult`
//                 sent whenever the Mac's desired state changes and the
//                 phone is connected.
//   phone → Mac   `state  {}`                → `AlarmStatePayload`
//                 pulled by the phone on every connect, foreground and
//                 background refresh.
//   phone → Mac   `report AlarmApplyResult`  → `{ok:true}`
//                 what the phone actually scheduled after a pull.
// The Mac-side `ReminderStore` is the author (one alarm per reminder
// occurrence × pre-alert); the phone reconciles its AlarmKit alarms to it.

public enum AlarmVerb {
    public static let apply = "apply"
    public static let state = "state"
    public static let report = "report"
}

/// One desired alarm. `fireAt` is ISO8601 with timezone (`fire_at`), so the
/// instant is unambiguous across devices; `id` is a lowercase UUID string
/// (AlarmKit alarm ids are UUIDs — the same id is used on both sides).
public struct PhoneAlarm: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var fireAt: String
    public var note: String?
    /// Reminder grouping: the reminder this alarm is one trigger of, its
    /// plain title, the occurrence it belongs to and the lead in seconds
    /// before it — so the phone lists ONE reminder with N triggers.
    public var groupID: String?
    public var groupTitle: String?
    public var dueAt: String?
    public var lead: Int?

    public init(id: String, title: String, fireAt: String, note: String? = nil,
                groupID: String? = nil, groupTitle: String? = nil, dueAt: String? = nil, lead: Int? = nil) {
        self.id = id
        self.title = title
        self.fireAt = fireAt
        self.note = note
        self.groupID = groupID
        self.groupTitle = groupTitle
        self.dueAt = dueAt
        self.lead = lead
    }

    public enum CodingKeys: String, CodingKey {
        case id, title, note, lead
        case fireAt = "fire_at"
        case groupID = "group_id"
        case groupTitle = "group_title"
        case dueAt = "due_at"
    }

    public var fireDate: Date? { AlarmDates.parse(fireAt) }
    public var dueDate: Date? { dueAt.flatMap(AlarmDates.parse) }
}

/// Full desired state — the phone reconciles its AlarmKit alarms to this.
public struct AlarmStatePayload: Codable, Equatable, Sendable {
    public var alarms: [PhoneAlarm]
    public var revision: Int

    public init(alarms: [PhoneAlarm], revision: Int) {
        self.alarms = alarms
        self.revision = revision
    }
}

public struct AlarmFailure: Codable, Equatable, Sendable {
    public var id: String
    public var error: String
    public init(id: String, error: String) { self.id = id; self.error = error }
}

/// What the phone did with a state payload.
public struct AlarmApplyResult: Codable, Equatable, Sendable {
    /// Ids now scheduled in AlarmKit (newly scheduled + already present).
    public var scheduled: [String]
    public var failed: [AlarmFailure]
    /// `authorized` | `denied` | `not_determined` | `unavailable`.
    public var authorization: String
    public var deviceName: String
    public var revision: Int

    public init(scheduled: [String], failed: [AlarmFailure], authorization: String, deviceName: String, revision: Int) {
        self.scheduled = scheduled
        self.failed = failed
        self.authorization = authorization
        self.deviceName = deviceName
        self.revision = revision
    }

    public enum CodingKeys: String, CodingKey {
        case scheduled, failed, authorization, revision
        case deviceName = "device_name"
    }
}

public enum AlarmDates {
    private static let withFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func parse(_ s: String) -> Date? {
        plain.date(from: s) ?? withFractional.date(from: s)
    }

    public static func string(_ d: Date) -> String { plain.string(from: d) }
}
