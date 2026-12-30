import CoreGraphics
import EventKit
import Foundation
import SanctuaryCore

/// The events of the iPhone's calendars that can be changed, up to eight years ahead and however long past. Reminders
/// are left out. An event with invited people is read, and never changed or removed, so that nothing is sent to them.
final class CalendarStoreAccessor: RecordStoreAccessor, @unchecked Sendable {
    private let store = EKEventStore()

    private static let year: TimeInterval = 365 * 24 * 3600
    private static let earliest = Date(timeIntervalSince1970: 0)
    private static var latest: Date { Date().addingTimeInterval(8 * year) }

    func access() -> RecordAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .full
        case .writeOnly: .limited
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    func requestAccess() async -> RecordAccess {
        if access() == .notAsked {
            _ = try? await store.requestFullAccessToEvents()
        }
        return access()
    }

    func records() async throws -> [LocalRecord] {
        let calendars = store.calendars(for: .event).filter(\.allowsContentModifications)
        guard !calendars.isEmpty else { return [] }
        var records: [LocalRecord] = []
        for dates in series(in: calendars).values {
            guard let first = dates.first(where: { !$0.isDetached }),
                // The first occurrence stands for a repeating event.
                let event = event(first.calendarItemIdentifier)
            else { continue }
            records.append(try Self.record(event, dates: dates))
        }
        return records.sorted { $0.id < $1.id }
    }

    func record(_ id: String) async -> LocalRecord? {
        guard let event = event(id) else { return nil }
        return try? current(event)
    }

    func sources() async -> Set<String> {
        Set(store.sources.map(\.sourceIdentifier))
    }

    func add(_ content: Data) async throws -> LocalRecord {
        let entry = try Self.entry(content)
        let event = EKEvent(eventStore: store)
        event.calendar = calendar(named: entry.calendar, color: entry.color) ?? store.defaultCalendarForNewEvents
        EventKitEvents.fill(event, from: entry)
        try save(event)
        try apply(entry.changes, to: event)
        return try current(event)
    }

    func update(_ id: String, to content: Data) async throws -> LocalRecord {
        let entry = try Self.entry(content)
        guard let event = event(id) else { throw SanctuaryError.recordUnavailable }
        guard !event.hasAttendees else { return try current(event) }
        if let calendar = calendar(named: entry.calendar, color: entry.color),
            calendar.title != event.calendar.title {
            event.calendar = calendar
        }
        EventKitEvents.fill(event, from: entry)
        try save(event)
        try apply(entry.changes, to: event)
        return try current(event)
    }

    func remove(_ id: String) async throws {
        guard let event = event(id), !event.hasAttendees else { throw SanctuaryError.recordUnavailable }
        do {
            try store.remove(event, span: .futureEvents)
        } catch {
            throw SanctuaryError.recordUnavailable
        }
    }

    private func event(_ id: String) -> EKEvent? {
        store.calendarItem(withIdentifier: id) as? EKEvent
    }

    private func current(_ event: EKEvent) throws -> LocalRecord {
        let dates =
            event.hasRecurrenceRules
            ? series(in: [event.calendar])[Self.series(of: event)] ?? [event] : [event]
        return try Self.record(event, dates: dates)
    }

    /// Every event and every date of the repeating ones, under what they share.
    private func series(in calendars: [EKCalendar]) -> [String: [EKEvent]] {
        var found: [String: [EKEvent]] = [:]
        var from = Self.earliest
        let end = Self.latest
        // iOS looks at four years at a time at most.
        while from < end {
            let to = min(from.addingTimeInterval(3 * Self.year), end)
            let predicate = store.predicateForEvents(withStart: from, end: to, calendars: calendars)
            for event in store.events(matching: predicate) {
                let series = Self.series(of: event)
                let known = found[series] ?? []
                // One that reaches into the next span is found again there.
                if !known.contains(where: { $0.occurrenceDate == event.occurrenceDate }) {
                    found[series, default: []].append(event)
                }
            }
            from = to
        }
        return found
    }

    private static func series(of event: EKEvent) -> String {
        EventKitEvents.series(event.calendarItemExternalIdentifier)
    }

    /// The store's event for a date of a repeating one.
    private func date(_ date: Date, of event: EKEvent) -> EKEvent? {
        let predicate = store.predicateForEvents(
            withStart: date.addingTimeInterval(-24 * 3600), end: date.addingTimeInterval(48 * 3600),
            calendars: [event.calendar])
        return store.events(matching: predicate).first {
            Self.series(of: $0) == Self.series(of: event)
                && abs($0.occurrenceDate.timeIntervalSince(date)) < 12 * 3600
        }
    }

    private func apply(_ changes: [EventEntry.Change]?, to series: EKEvent) throws {
        for change in changes ?? [] {
            // Gone already, or not part of the series any more.
            guard let event = date(change.date, of: series) else { continue }
            do {
                if change.isCancelled {
                    try store.remove(event, span: .thisEvent)
                    continue
                }
                if let title = change.title { event.title = title }
                if let start = change.start { event.startDate = start }
                if let end = change.end { event.endDate = end }
                if let location = change.location { event.location = location }
                if let notes = change.notes { event.notes = notes }
                if let alarms = change.alarms { event.alarms = EventKitEvents.alarms(alarms) }
                try store.save(event, span: .thisEvent)
            } catch {
                throw SanctuaryError.recordUnavailable
            }
        }
    }

    /// The calendar of that name, made if there is none.
    private func calendar(named name: String?, color: String?) -> EKCalendar? {
        guard let name, !name.isEmpty else { return nil }
        let calendars = store.calendars(for: .event)
        if let found = calendars.first(where: { $0.title == name && $0.allowsContentModifications }) {
            return found
        }
        let made = EKCalendar(for: .event, eventStore: store)
        made.title = name
        made.source = store.defaultCalendarForNewEvents?.source
        if let value = color.flatMap({ Int($0, radix: 16) }) {
            made.cgColor = CGColor(
                srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        // Some accounts do not let apps make calendars.
        return (try? store.saveCalendar(made, commit: true)) == nil ? nil : made
    }

    private func save(_ event: EKEvent) throws {
        do {
            try store.save(event, span: .futureEvents)
        } catch {
            throw SanctuaryError.recordUnavailable
        }
    }

    private static func entry(_ content: Data) throws -> EventEntry {
        guard let entry = try? RecordCoding.decode(EventEntry.self, from: content) else {
            throw SanctuaryError.recordUnavailable
        }
        return entry
    }

    private static func record(_ event: EKEvent, dates: [EKEvent]) throws -> LocalRecord {
        var entry = EventKitEvents.entry(of: event)
        entry.calendar = event.calendar?.title
        entry.color = color(of: event.calendar)
        entry.changes = changes(of: event, entry: entry, dates: dates)
        return LocalRecord(
            id: event.calendarItemIdentifier, content: try RecordCoding.encode(entry),
            source: event.calendar?.source?.sourceIdentifier ?? "")
    }

    private static func color(of calendar: EKCalendar?) -> String? {
        let space = CGColorSpace(name: CGColorSpace.sRGB)
        guard let space, let color = calendar?.cgColor?.converted(to: space, intent: .defaultIntent, options: nil),
            let parts = color.components, parts.count >= 3
        else { return nil }
        return parts.prefix(3).map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
    }

    /// The dates of a repeating event that differ from the others or were cancelled.
    private static func changes(of event: EKEvent, entry: EventEntry, dates: [EKEvent]) -> [EventEntry.Change]? {
        guard let rule = entry.repeats else { return nil }
        var changes = dates.filter(\.isDetached).map { date in
            var change = EventEntry.Change(date: date.occurrenceDate)
            let other = EventKitEvents.entry(of: date)
            if other.title != entry.title { change.title = other.title }
            change.start = other.start
            change.end = other.end
            if other.location != entry.location { change.location = other.location }
            if other.notes != entry.notes { change.notes = other.notes }
            if other.alarms != entry.alarms { change.alarms = other.alarms ?? [] }
            return change
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = event.timeZone ?? .current
        calendar.firstWeekday = event.recurrenceRules?.first.map { $0.firstDayOfTheWeek }.flatMap { $0 > 0 ? $0 : nil } ?? 2
        // Not up to the very end of what was looked at, where a date may be missing only for being outside it.
        let end = latest.addingTimeInterval(-7 * 24 * 3600)
        let begin = max(entry.start, earliest.addingTimeInterval(7 * 24 * 3600))
        if begin < end {
            changes += RepeatDates.cancelled(
                of: rule, from: entry.start, present: dates.map(\.occurrenceDate), between: begin...end,
                calendar: calendar
            ).map { EventEntry.Change(date: $0, isCancelled: true) }
        }
        return changes.isEmpty ? nil : changes.sorted { $0.date < $1.date }
    }
}
