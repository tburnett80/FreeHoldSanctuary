import Foundation
import Testing

@testable import SanctuaryCore

#if canImport(EventKit)
import EventKit
#endif

@Suite struct RepeatDatesTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.firstWeekday = 2
        return calendar
    }

    private func date(_ text: String) -> Date {
        let parts = text.split(separator: "-").map { Int($0)! }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 9))!
    }

    private func days(_ rule: EventEntry.Repeat, _ start: String, _ end: String) -> [String] {
        let style = Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()
        return RepeatDates.starts(of: rule, from: date(start), through: date(end), calendar: calendar)!
            .map { $0.formatted(style) }
    }

    @Test func daily_AcrossAClockChange_KeepsTheTime() {
        let starts = RepeatDates.starts(
            of: .init(frequency: .daily), from: date("2027-03-13"), through: date("2027-03-15"), calendar: calendar)!
        #expect(starts.map { calendar.component(.hour, from: $0) } == [9, 9, 9])
    }

    @Test func weekly_EveryOtherWeekOnTwoDays_WithACount() {
        let rule = EventEntry.Repeat(frequency: .weekly, interval: 2, weekdays: [2, 4], count: 4)
        #expect(days(rule, "2027-01-04", "2027-12-31") == ["2027-01-04", "2027-01-06", "2027-01-18", "2027-01-20"])
    }

    @Test func weekly_NoDaysGiven_IsTheStartingDay() {
        #expect(days(.init(frequency: .weekly), "2027-01-05", "2027-01-20") == ["2027-01-05", "2027-01-12", "2027-01-19"])
    }

    @Test func monthly_SecondAndLastWeekday_AndDaysFromTheEnd() {
        var second = EventEntry.Repeat(frequency: .monthly, weekdays: [3])
        second.weekNumbers = [2]
        #expect(days(second, "2027-01-12", "2027-03-31") == ["2027-01-12", "2027-02-09", "2027-03-09"])
        second.weekNumbers = [-1]
        #expect(days(second, "2027-01-26", "2027-02-28") == ["2027-01-26", "2027-02-23"])
        var last = EventEntry.Repeat(frequency: .monthly)
        last.daysOfMonth = [-1]
        #expect(days(last, "2027-01-31", "2027-03-31") == ["2027-01-31", "2027-02-28", "2027-03-31"])
        var workday = EventEntry.Repeat(frequency: .monthly, weekdays: [2, 3, 4, 5, 6])
        workday.positions = [-1]
        #expect(days(workday, "2027-01-29", "2027-02-28") == ["2027-01-29", "2027-02-26"])
    }

    @Test func yearly_OnTheStartingDay_UntilADate() {
        let rule = EventEntry.Repeat(frequency: .yearly, until: date("2029-06-01"))
        #expect(days(rule, "2027-05-02", "2040-01-01") == ["2027-05-02", "2028-05-02", "2029-05-02"])
    }

    @Test func cancelled_IsWhatTheRuleHasAndIsNotThere() {
        let rule = EventEntry.Repeat(frequency: .daily, count: 4)
        let span = date("2027-01-01")...date("2027-02-01")
        let found = RepeatDates.cancelled(
            of: rule, from: date("2027-01-01"), present: [date("2027-01-01"), date("2027-01-03"), date("2027-01-04")],
            between: span, calendar: calendar)
        #expect(found == [date("2027-01-02")])
        // Something there that the rule does not have means the rule is not understood.
        #expect(
            RepeatDates.cancelled(
                of: rule, from: date("2027-01-01"), present: [date("2027-01-09")], between: span, calendar: calendar
            ).isEmpty)
        var strange = rule
        strange.daysOfYear = [1]
        #expect(
            RepeatDates.cancelled(of: strange, from: date("2027-01-01"), present: [], between: span, calendar: calendar)
                .isEmpty)
    }
}

@Suite struct EventEntryTests {
    @Test func invited_BecomeNotes_AndStillMatch() throws {
        var event = EventEntry(title: "Lunch", start: Sample.now, end: Sample.now.addingTimeInterval(60))
        event.notes = "Bring cake"
        event.invited = ["Ann", "Bo"]
        let restored = event.withoutInvitations
        #expect(restored.invited == nil && restored.notes == "Bring cake\n\nInvited: Ann, Bo")
        let match = try EventRecordEngine().match(RecordCoding.encode(restored), RecordCoding.encode(event))
        #expect(match == .identical)
    }

    @Test func nothingToSay_IsLeftOutOfTheRecord() throws {
        let event = EventEntry(title: "Lunch", start: Sample.now, end: Sample.now)
        let text = String(decoding: try RecordCoding.encode(event), as: UTF8.self)
        #expect(!text.contains("alarms") && !text.contains("changes") && !text.contains("calendar"))
    }

    #if canImport(EventKit)
    @Test func changedDate_BelongsToItsSeries() {
        #expect(EventKitEvents.series("A-1/RID=821977200") == "A-1" && EventKitEvents.series("A-1") == "A-1")
    }

    @Test func event_WithAlarmsAndAPlace_SurvivesTheWayBackAndForth() {
        var entry = EventEntry(title: "Dentist", start: Sample.now, end: Sample.now.addingTimeInterval(3_600))
        entry.timeZone = "Europe/Paris"
        entry.location = "Clinic"
        entry.place = .init(title: "Clinic", latitude: 48.5, longitude: 2.25, radius: 100)
        var near = EventEntry.Alarm(offset: 0)
        near.place = .init(title: "Home", latitude: 1, longitude: 2, radius: 50)
        near.onArriving = false
        entry.alarms = [.init(offset: -600), near, .init(date: Sample.now)]
        entry.repeats = .init(frequency: .weekly, weekdays: [2])

        let event = EKEvent(eventStore: EKEventStore())
        EventKitEvents.fill(event, from: entry)
        let back = EventKitEvents.entry(of: event)

        #expect(back.place == entry.place && back.location == "Clinic")
        #expect(back.alarms == [.init(offset: -600), near, .init(date: Sample.now)])
        #expect(back.repeats?.weekdays == [2] && back.repeats?.frequency == .weekly && back.title == "Dentist" && back.timeZone == "Europe/Paris")
    }
    #endif
}
