import XCTest
@testable import OrchestratorCore

/// Pure-function tests for the reminder engine: date + lead parsing,
/// occurrence expansion (recurrence, completion, until/count) and alert
/// materialisation (pre-alerts, deterministic ids, horizon).
final class ReminderScheduleTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Bucharest")!
        c.firstWeekday = 2
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 10, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func reminder(due: Date, recurrence: ReminderRecurrence? = nil, preAlerts: [Int] = [0],
                          completedThrough: Date? = nil, completed: Bool = false) -> Reminder {
        Reminder(id: "r1", title: "Dentist", note: "Bring card", dueAt: AlarmDates.string(due),
                 recurrence: recurrence, preAlerts: preAlerts, completed: completed,
                 completedThrough: completedThrough.map(AlarmDates.string),
                 createdAt: "", updatedAt: "")
    }

    // MARK: - Parsing

    func testDateOnlyIsNineLocal() throws {
        let (d, hasTime) = try ReminderDates.parse("2026-09-03", calendar: cal)
        XCTAssertFalse(hasTime)
        XCTAssertEqual(d, date(2026, 9, 3, 9))
    }

    func testDateTimeShapes() throws {
        XCTAssertEqual(try ReminderDates.parse("2026-09-03T10:00", calendar: cal).date, date(2026, 9, 3))
        XCTAssertEqual(try ReminderDates.parse("2026-09-03T10:00:00", calendar: cal).date, date(2026, 9, 3))
        XCTAssertEqual(try ReminderDates.parse("2026-09-03T10:00:00+03:00", calendar: cal).date, date(2026, 9, 3))
    }

    func testGarbageAndOverflowThrow() {
        XCTAssertThrowsError(try ReminderDates.parse("next tuesday"))
        XCTAssertThrowsError(try ReminderDates.parse("2026-13-45"))
        XCTAssertThrowsError(try ReminderDates.parse("2026-02-30"))
    }

    func testOffsets() throws {
        XCTAssertEqual(try ReminderOffset.parse("-1w"), 604_800)
        XCTAssertEqual(try ReminderOffset.parse("2d"), 172_800)
        XCTAssertEqual(try ReminderOffset.parse("-3h"), 10_800)
        XCTAssertEqual(try ReminderOffset.parse("-15m"), 900)
        XCTAssertEqual(try ReminderOffset.parse("0"), 0)
        XCTAssertThrowsError(try ReminderOffset.parse("soon"))
        XCTAssertEqual(ReminderOffset.string(604_800), "-1w")
        XCTAssertEqual(ReminderOffset.string(172_800), "-2d")
        XCTAssertEqual(ReminderOffset.humanLead(172_800), "in 2 days")
        XCTAssertEqual(ReminderOffset.humanLead(0), "now")
    }

    // MARK: - Occurrences

    func testSingleOccurrence() {
        let r = reminder(due: date(2026, 9, 3))
        XCTAssertEqual(ReminderSchedule.occurrences(of: r, from: date(2026, 8, 25), calendar: cal), [date(2026, 9, 3)])
        XCTAssertEqual(ReminderSchedule.occurrences(of: r, from: date(2026, 9, 4), calendar: cal), [])
    }

    func testEveryTwoWeeks() {
        let r = reminder(due: date(2026, 9, 3), recurrence: ReminderRecurrence(frequency: .weekly, interval: 2))
        let occ = ReminderSchedule.occurrences(of: r, from: date(2026, 8, 25), limit: 3, calendar: cal)
        XCTAssertEqual(occ, [date(2026, 9, 3), date(2026, 9, 17), date(2026, 10, 1)])
    }

    func testYearlyWithCount() {
        let r = reminder(due: date(2026, 9, 3), recurrence: ReminderRecurrence(frequency: .yearly, count: 2))
        let occ = ReminderSchedule.occurrences(of: r, from: date(2026, 8, 25), calendar: cal)
        XCTAssertEqual(occ, [date(2026, 9, 3), date(2027, 9, 3)])
    }

    func testMonthlyUntil() {
        let r = reminder(due: date(2026, 9, 3),
                         recurrence: ReminderRecurrence(frequency: .monthly, until: AlarmDates.string(date(2026, 11, 30))))
        let occ = ReminderSchedule.occurrences(of: r, from: date(2026, 8, 25), calendar: cal)
        XCTAssertEqual(occ, [date(2026, 9, 3), date(2026, 10, 3), date(2026, 11, 3)])
    }

    func testWeeklyOnDays() {
        // Due Thu 3 Sep 2026; Mon + Fri each week.
        let r = reminder(due: date(2026, 9, 3), recurrence: ReminderRecurrence(frequency: .weekly, daysOfWeek: [2, 6]))
        let occ = ReminderSchedule.occurrences(of: r, from: date(2026, 8, 25), limit: 3, calendar: cal)
        XCTAssertEqual(occ, [date(2026, 9, 4), date(2026, 9, 7), date(2026, 9, 11)])
    }

    func testCompletedThroughSkipsOccurrence() {
        let r = reminder(due: date(2026, 9, 3), recurrence: ReminderRecurrence(frequency: .weekly),
                         completedThrough: date(2026, 9, 3))
        XCTAssertEqual(ReminderSchedule.nextOccurrence(of: r, from: date(2026, 9, 1), calendar: cal), date(2026, 9, 10))
    }

    func testCurrentOccurrenceLaterTheSameDay() {
        let r = reminder(due: date(2026, 9, 3), recurrence: ReminderRecurrence(frequency: .weekly))
        XCTAssertEqual(ReminderSchedule.currentOccurrence(of: r, now: date(2026, 9, 3, 18), calendar: cal), date(2026, 9, 3))
    }

    func testCompletedReminderHasNoOccurrences() {
        let r = reminder(due: date(2026, 9, 3), completed: true)
        XCTAssertTrue(ReminderSchedule.occurrences(of: r, from: date(2026, 8, 1), calendar: cal).isEmpty)
    }

    // MARK: - Alerts

    func testPreAlertsExpandToOneAlarmEach() {
        let r = reminder(due: date(2026, 9, 3), preAlerts: [604_800, 172_800, 86_400, 0])
        let alerts = ReminderSchedule.desiredAlerts(for: [r], now: date(2026, 8, 20), calendar: cal)
        XCTAssertEqual(alerts.map(\.fireDate), [date(2026, 8, 27), date(2026, 9, 1), date(2026, 9, 2), date(2026, 9, 3)])
        XCTAssertEqual(alerts[0].title, "Dentist — in 1 week")
        XCTAssertEqual(alerts[3].title, "Dentist")
        XCTAssertTrue(alerts[1].note?.hasPrefix("Due Thu 3 Sep, 10:00") ?? false)
        XCTAssertEqual(alerts[3].note, "Bring card")
        XCTAssertEqual(Set(alerts.map(\.id)).count, 4)
        XCTAssertNotNil(UUID(uuidString: alerts[0].id))
    }

    func testPastPreAlertsAreDropped() {
        let r = reminder(due: date(2026, 9, 3), preAlerts: [604_800, 0])
        let alerts = ReminderSchedule.desiredAlerts(for: [r], now: date(2026, 8, 30), calendar: cal)
        XCTAssertEqual(alerts.map(\.fireDate), [date(2026, 9, 3)])
    }

    func testIDsAreDeterministic() {
        XCTAssertEqual(ReminderSchedule.alertID(reminderID: "a", occurrenceAt: "x", offset: 1),
                       ReminderSchedule.alertID(reminderID: "a", occurrenceAt: "x", offset: 1))
        XCTAssertNotEqual(ReminderSchedule.alertID(reminderID: "a", occurrenceAt: "x", offset: 1),
                          ReminderSchedule.alertID(reminderID: "a", occurrenceAt: "x", offset: 2))
    }

    func testNextOccurrenceIsPlannedBeyondHorizon() {
        // Due in ~6 months with a 1-week lead: both alarms must exist now.
        let r = reminder(due: date(2027, 2, 13, 8), preAlerts: [604_800, 0])
        let alerts = ReminderSchedule.desiredAlerts(for: [r], now: date(2026, 8, 25), calendar: cal)
        XCTAssertEqual(alerts.map(\.fireDate), [date(2027, 2, 6, 8), date(2027, 2, 13, 8)])
        // Yearly: only the next occurrence, not next year's too.
        let y = reminder(due: date(2027, 2, 13, 8), recurrence: ReminderRecurrence(frequency: .yearly), preAlerts: [0])
        XCTAssertEqual(ReminderSchedule.desiredAlerts(for: [y], now: date(2026, 8, 25), calendar: cal).count, 1)
    }

    func testHorizonBoundsDailyExpansion() {
        let r = reminder(due: date(2026, 9, 1), recurrence: ReminderRecurrence(frequency: .daily))
        let alerts = ReminderSchedule.desiredAlerts(for: [r], now: date(2026, 8, 31), calendar: cal)
        XCTAssertEqual(alerts.count, ReminderSchedule.maxOccurrences)
        XCTAssertTrue(alerts.allSatisfy { ($0.fireDate ?? .distantPast) <= date(2026, 8, 31).addingTimeInterval(ReminderSchedule.horizon) })
    }

    // MARK: - Persistence compatibility

    func testAlertDecodesWithoutReminderTitle() throws {
        // Shape written by the first build (no `reminderTitle`) must still load.
        let json = """
        {"id":"a","reminderID":"r","occurrenceAt":"2027-02-13T08:00:00Z","offset":604800,
         "fireAt":"2027-02-06T08:00:00Z","title":"Dentist — in 1 week","note":null}
        """
        let a = try JSONDecoder().decode(ReminderAlert.self, from: Data(json.utf8))
        XCTAssertEqual(a.reminderTitle, "Dentist")
        XCTAssertEqual(a.asPhoneAlarm.groupTitle, "Dentist")
        XCTAssertEqual(a.asPhoneAlarm.lead, 604800)
    }
}

final class ReminderRingerSelectionTests: XCTestCase {
    private func rec(_ id: String, fire: Date, status: String = "scheduled", rung: Bool? = nil) -> ReminderStore.AlertRecord {
        let a = ReminderAlert(id: id, reminderID: "r", occurrenceAt: AlarmDates.string(fire), offset: 0,
                              fireAt: AlarmDates.string(fire), title: "T", note: nil, reminderTitle: "T")
        return .init(alert: a, status: status, lastError: nil, deviceName: nil, createdAt: "", updatedAt: "",
                     rung: rung)
    }

    func testOnlyFreshUnrungLiveAlertsRing() {
        let now = Date()
        let records = [
            rec("fresh", fire: now.addingTimeInterval(-5)),
            rec("future", fire: now.addingTimeInterval(30)),
            rec("stale", fire: now.addingTimeInterval(-3600)),
            rec("cancelled", fire: now.addingTimeInterval(-5), status: "cancelled"),
            rec("rung", fire: now.addingTimeInterval(-5), rung: true),
        ]
        let (due, mark) = ReminderStore.dueForRinging(records, now: now, grace: 120)
        XCTAssertEqual(due.map(\.id), ["fresh"])
        XCTAssertEqual(mark, [0, 2])   // stale is marked rung silently, never rings
    }
}

final class ReminderAlertIDFixtureTests: XCTestCase {
    /// Pinned alarm id: the phone's AlarmKit alarms carry these ids, so a
    /// change here would duplicate every scheduled alarm.
    func testAlertIDMatchesServer() {
        XCTAssertEqual(ReminderSchedule.alertID(reminderID: "r1", occurrenceAt: "2027-02-13T08:00:00Z", offset: 604_800),
                       "32e9cb03-4d08-4f63-ab17-22d6a67637b6")
    }
}
