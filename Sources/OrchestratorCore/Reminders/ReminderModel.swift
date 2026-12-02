import CryptoKit
import Foundation

// Reminders — the Mac-side model behind the assistant's `*_reminder` tools.
//
// A `Reminder` is what the user asked for ("dentist on the 3rd at 10, warn
// me a week, two days and a day before, every year"). It is NOT what the
// phone sees: `ReminderSchedule.desiredAlerts` expands each reminder into
// concrete `ReminderAlert`s — one per (occurrence × pre-alert) inside a
// rolling horizon — and every alert becomes ONE AlarmKit alarm on the
// phone through the phone link's `alarm` stream (`PhoneAlarm`).
// Alert ids are deterministic (SHA-256 of reminder id + occurrence +
// offset, folded into a UUID) so re-expanding never duplicates an alarm.

public struct ReminderRecurrence: Codable, Equatable, Sendable {
    public enum Frequency: String, Codable, Sendable { case daily, weekly, monthly, yearly }
    public var frequency: Frequency
    /// Every N units (1 = every day/week/month/year; 2 with weekly = every two weeks).
    public var interval: Int
    /// Weekly only: 1 = Sunday … 7 = Saturday. nil/empty = the due date's weekday.
    public var daysOfWeek: [Int]?
    /// ISO8601 instant after which no occurrence happens.
    public var until: String?
    /// Total number of occurrences (including the first).
    public var count: Int?

    public init(frequency: Frequency, interval: Int = 1, daysOfWeek: [Int]? = nil, until: String? = nil, count: Int? = nil) {
        self.frequency = frequency
        self.interval = interval
        self.daysOfWeek = daysOfWeek
        self.until = until
        self.count = count
    }
}

public struct Reminder: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var note: String?
    /// The (first) due instant, ISO8601 with timezone.
    public var dueAt: String
    public var recurrence: ReminderRecurrence?
    /// Seconds BEFORE due for each alert; 0 = at the due time. Sorted
    /// descending (earliest warning first). Always non-empty.
    public var preAlerts: [Int]
    /// Done for good (non-repeating completed, or a series exhausted).
    public var completed: Bool
    /// Repeating: the latest occurrence the user marked done — earlier
    /// occurrences (and their alerts) are dropped.
    public var completedThrough: String?
    public var createdAt: String
    public var updatedAt: String

    public var dueDate: Date? { AlarmDates.parse(dueAt) }
    public var isRepeating: Bool { recurrence != nil }
}

/// One concrete alarm the phone should ring: a (reminder, occurrence,
/// pre-alert) triple.
public struct ReminderAlert: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var reminderID: String
    /// The occurrence this alert belongs to (ISO8601).
    public var occurrenceAt: String
    /// Seconds before the occurrence.
    public var offset: Int
    public var fireAt: String
    public var title: String
    public var note: String?

    /// Plain reminder title (the alarm `title` carries the lead suffix).
    /// Added after the first persisted shape — decodes with a fallback so
    /// an older `reminders.json` still loads (a decode failure would be
    /// fatal: the store starts empty and the next save wipes the file).
    public var reminderTitle: String

    public init(id: String, reminderID: String, occurrenceAt: String, offset: Int, fireAt: String,
                title: String, note: String?, reminderTitle: String) {
        self.id = id; self.reminderID = reminderID; self.occurrenceAt = occurrenceAt; self.offset = offset
        self.fireAt = fireAt; self.title = title; self.note = note; self.reminderTitle = reminderTitle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        reminderID = try c.decode(String.self, forKey: .reminderID)
        occurrenceAt = try c.decode(String.self, forKey: .occurrenceAt)
        offset = try c.decode(Int.self, forKey: .offset)
        fireAt = try c.decode(String.self, forKey: .fireAt)
        title = try c.decode(String.self, forKey: .title)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        reminderTitle = try c.decodeIfPresent(String.self, forKey: .reminderTitle)
            ?? title.components(separatedBy: " — in ").first ?? title
    }

    public var fireDate: Date? { AlarmDates.parse(fireAt) }
    public var occurrenceDate: Date? { AlarmDates.parse(occurrenceAt) }

    public var asPhoneAlarm: PhoneAlarm {
        PhoneAlarm(id: id, title: title, fireAt: fireAt, note: note,
                    groupID: reminderID, groupTitle: reminderTitle, dueAt: occurrenceAt, lead: offset)
    }
}

// MARK: - Parsing helpers (agent-facing strings)

public struct ReminderError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public var description: String { message }
    public init(_ m: String) { message = m }
}

public enum ReminderDates {
    /// Parses `yyyy-MM-dd` (→ 09:00 local, `hasTime == false`) or an
    /// ISO8601 date-time with or without seconds / timezone (naive =
    /// local). Rejects overflow dates explicitly — `Calendar` would
    /// silently normalise `2026-13-45` into a valid-but-wrong date.
    public static func parse(_ raw: String, calendar: Calendar = .current) throws -> (date: Date, hasTime: Bool) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count == 10, !s.contains("T") {
            let parts = s.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]),
                  let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 9)),
                  calendar.dateComponents([.day], from: date).day == parts[2] else {
                throw ReminderError("Invalid date: \(raw)")
            }
            return (date, false)
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = calendar.timeZone
        local.calendar = calendar
        local.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let localShort = DateFormatter()
        localShort.locale = Locale(identifier: "en_US_POSIX")
        localShort.timeZone = calendar.timeZone
        localShort.calendar = calendar
        localShort.dateFormat = "yyyy-MM-dd'T'HH:mm"
        guard let date = iso.date(from: s) ?? isoFrac.date(from: s) ?? local.date(from: s) ?? localShort.date(from: s) else {
            throw ReminderError("Could not parse date \"\(raw)\". Use yyyy-MM-dd or an ISO8601 date-time (e.g. 2026-08-25T15:00).")
        }
        return (date, true)
    }

    public static func localString(_ date: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.calendar = calendar
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.string(from: date)
    }
}

public enum ReminderOffset {
    /// `-1w`, `-2d`, `-1d`, `-3h`, `-15m`, `0` (leading `-` optional;
    /// `1w`, `2d` mean the same). Returns seconds before due.
    public static func parse(_ raw: String) throws -> Int {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s == "0" || s == "at due" || s == "at_due" { return 0 }
        if s.hasPrefix("-") { s.removeFirst() }
        guard let unit = s.last, let n = Int(s.dropLast()), n >= 0 else {
            throw ReminderError("Bad pre-alert \"\(raw)\" — use -15m, -3h, -1d, -1w or 0.")
        }
        switch unit {
        case "m": return n * 60
        case "h": return n * 3600
        case "d": return n * 86400
        case "w": return n * 7 * 86400
        default: throw ReminderError("Bad pre-alert \"\(raw)\" — use -15m, -3h, -1d, -1w or 0.")
        }
    }

    public static func string(_ seconds: Int) -> String {
        if seconds == 0 { return "0" }
        if seconds % (7 * 86400) == 0 { return "-\(seconds / (7 * 86400))w" }
        if seconds % 86400 == 0 { return "-\(seconds / 86400)d" }
        if seconds % 3600 == 0 { return "-\(seconds / 3600)h" }
        return "-\(seconds / 60)m"
    }

    /// "in 1 week", "in 2 days", "in 3 hours", "in 15 min", "now".
    public static func humanLead(_ seconds: Int) -> String {
        if seconds == 0 { return "now" }
        func plural(_ n: Int, _ unit: String) -> String { "in \(n) \(unit)\(n == 1 ? "" : "s")" }
        if seconds % (7 * 86400) == 0 { return plural(seconds / (7 * 86400), "week") }
        if seconds % 86400 == 0 { return plural(seconds / 86400, "day") }
        if seconds % 3600 == 0 { return plural(seconds / 3600, "hour") }
        return "in \(seconds / 60) min"
    }
}

// MARK: - Schedule expansion

public enum ReminderSchedule {
    /// How far ahead alerts are materialised on the phone. Anything later
    /// is added by the hourly re-expansion as it rolls into view.
    public static let horizon: TimeInterval = 120 * 86400
    /// Occurrences considered per reminder per expansion (a daily reminder
    /// over 120 days would otherwise expand into hundreds of alarms).
    public static let maxOccurrences = 40

    /// Occurrences of `reminder` (excluding completed ones) whose date is
    /// ≥ `from`, in order, capped by `limit` / the rule's until / count.
    public static func occurrences(of reminder: Reminder, from: Date, limit: Int = maxOccurrences,
                                   calendar: Calendar = .current) -> [Date] {
        guard !reminder.completed, let due = reminder.dueDate else { return [] }
        let doneThrough = reminder.completedThrough.flatMap(AlarmDates.parse)
        func accepted(_ d: Date) -> Bool {
            if let doneThrough, d <= doneThrough { return false }
            return d >= from
        }
        guard let rule = reminder.recurrence else {
            return accepted(due) ? [due] : []
        }
        let until = rule.until.flatMap(AlarmDates.parse)
        let interval = max(1, rule.interval)
        var out: [Date] = []
        var produced = 0
        let maxProduced = rule.count ?? Int.max

        func emit(_ d: Date) -> Bool {   // false = stop
            if let until, d > until { return false }
            if produced >= maxProduced { return false }
            produced += 1
            if accepted(d) { out.append(d) }
            return out.count < limit
        }

        if rule.frequency == .weekly, let days = rule.daysOfWeek?.filter({ (1...7).contains($0) }), !days.isEmpty {
            // Walk week by week from the due date's week; inside each
            // week emit the listed weekdays at the due time of day.
            let sorted = Array(Set(days)).sorted()
            let time = calendar.dateComponents([.hour, .minute, .second], from: due)
            var weekStart = calendar.dateInterval(of: .weekOfYear, for: due)?.start ?? due
            var guardCount = 0
            outer: while guardCount < 10_000 {
                guardCount += 1
                for wd in sorted {
                    let delta = (wd - calendar.firstWeekday + 7) % 7
                    guard let day = calendar.date(byAdding: .day, value: delta, to: weekStart),
                          let d = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0,
                                                second: time.second ?? 0, of: day) else { continue }
                    if d < due { continue }
                    if !emit(d) { break outer }
                }
                guard let next = calendar.date(byAdding: .weekOfYear, value: interval, to: weekStart) else { break }
                weekStart = next
                // Nothing more can be accepted once far past the horizon.
                if weekStart > from.addingTimeInterval(horizon * 4) { break }
            }
            return out
        }

        let unit: Calendar.Component
        switch rule.frequency {
        case .daily: unit = .day
        case .weekly: unit = .weekOfYear
        case .monthly: unit = .month
        case .yearly: unit = .year
        }
        var k = 0
        while k < 100_000 {
            guard let d = calendar.date(byAdding: unit, value: k * interval, to: due) else { break }
            if !emit(d) { break }
            if d > from.addingTimeInterval(horizon * 4) { break }
            k += 1
        }
        return out
    }

    /// The next occurrence at or after `from` (nil when none / completed).
    public static func nextOccurrence(of reminder: Reminder, from: Date, calendar: Calendar = .current) -> Date? {
        occurrences(of: reminder, from: from, limit: 1, calendar: calendar).first
    }

    /// The occurrence "in play" for completion: the first whose day
    /// hasn't ended yet (so "done" an hour after a 10:00 reminder still
    /// completes today's occurrence, not next week's).
    public static func currentOccurrence(of reminder: Reminder, now: Date, calendar: Calendar = .current) -> Date? {
        nextOccurrence(of: reminder, from: calendar.startOfDay(for: now), calendar: calendar)
    }

    /// Every alert that should exist on the phone right now. The NEXT
    /// occurrence of each reminder is always planned in full (a yearly
    /// reminder set today must show up on the phone today); the horizon
    /// only bounds how many FURTHER occurrences of a repeating reminder
    /// are expanded ahead of time.
    public static func desiredAlerts(for reminders: [Reminder], now: Date, calendar: Calendar = .current) -> [ReminderAlert] {
        var out: [ReminderAlert] = []
        let end = now.addingTimeInterval(horizon)
        for r in reminders where !r.completed {
            let maxLead = TimeInterval(r.preAlerts.max() ?? 0)
            var first = true
            // Start a day back so an occurrence due later today keeps its
            // remaining alerts.
            for occ in occurrences(of: r, from: now.addingTimeInterval(-86400), calendar: calendar) {
                if !first, occ.addingTimeInterval(-maxLead) > end { break }
                var emitted = false
                for offset in r.preAlerts {
                    let fire = occ.addingTimeInterval(-TimeInterval(offset))
                    guard fire > now.addingTimeInterval(30) else { continue }
                    guard first || fire <= end else { continue }
                    out.append(alert(for: r, occurrence: occ, offset: offset, fireAt: fire, calendar: calendar))
                    emitted = true
                }
                if emitted { first = false }
            }
        }
        return out
    }

    static func alert(for r: Reminder, occurrence: Date, offset: Int, fireAt: Date, calendar: Calendar) -> ReminderAlert {
        let occISO = AlarmDates.string(occurrence)
        let title = offset == 0 ? r.title : "\(r.title) — \(ReminderOffset.humanLead(offset))"
        var noteParts: [String] = []
        if offset != 0 {
            let f = DateFormatter()
            f.locale = .current
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.dateFormat = "EEE d MMM, HH:mm"
            noteParts.append("Due \(f.string(from: occurrence))")
        }
        if let n = r.note?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { noteParts.append(n) }
        return ReminderAlert(id: alertID(reminderID: r.id, occurrenceAt: occISO, offset: offset),
                             reminderID: r.id, occurrenceAt: occISO, offset: offset,
                             fireAt: AlarmDates.string(fireAt), title: title,
                             note: noteParts.isEmpty ? nil : noteParts.joined(separator: " · "),
                             reminderTitle: r.title)
    }

    /// Deterministic UUID (RFC 4122 v4-shaped, v8-ish semantics) so the
    /// same (reminder, occurrence, offset) always maps to the same alarm.
    public static func alertID(reminderID: String, occurrenceAt: String, offset: Int) -> String {
        let digest = SHA256.hash(data: Data("\(reminderID)|\(occurrenceAt)|\(offset)".utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let h = Array(hex)
        return "\(String(h[0..<8]))-\(String(h[8..<12]))-\(String(h[12..<16]))-\(String(h[16..<20]))-\(String(h[20..<32]))"
    }
}
