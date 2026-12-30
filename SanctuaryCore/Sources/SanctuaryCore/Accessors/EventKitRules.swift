#if canImport(EventKit)
import CoreLocation
import EventKit

/// Between EventKit's way of saying how an event repeats and FreeHold's, losing nothing of it.
public enum EventKitRules {
    public static func repeats(_ rule: EKRecurrenceRule) -> EventEntry.Repeat {
        let frequency: EventEntry.Repeat.Frequency =
            switch rule.frequency {
            case .daily: .daily
            case .weekly: .weekly
            case .monthly: .monthly
            default: .yearly
            }
        let days = rule.daysOfTheWeek ?? []
        var repeats = EventEntry.Repeat(
            frequency: frequency, interval: rule.interval, weekdays: days.map { $0.dayOfTheWeek.rawValue },
            until: rule.recurrenceEnd?.endDate,
            count: rule.recurrenceEnd.flatMap { $0.occurrenceCount > 0 ? $0.occurrenceCount : nil })
        repeats.weekNumbers = days.map(\.weekNumber)
        repeats.daysOfMonth = rule.daysOfTheMonth?.map(\.intValue) ?? []
        repeats.monthsOfYear = rule.monthsOfTheYear?.map(\.intValue) ?? []
        repeats.weeksOfYear = rule.weeksOfTheYear?.map(\.intValue) ?? []
        repeats.daysOfYear = rule.daysOfTheYear?.map(\.intValue) ?? []
        repeats.positions = rule.setPositions?.map(\.intValue) ?? []
        return repeats
    }

    public static func rule(_ repeats: EventEntry.Repeat) -> EKRecurrenceRule {
        let frequency: EKRecurrenceFrequency =
            switch repeats.frequency {
            case .daily: .daily
            case .weekly: .weekly
            case .monthly: .monthly
            case .yearly: .yearly
            }
        let days = repeats.weekdays.enumerated().compactMap { position, day in
            EKWeekday(rawValue: day).map {
                EKRecurrenceDayOfWeek(
                    $0, weekNumber: position < repeats.weekNumbers.count ? repeats.weekNumbers[position] : 0)
            }
        }
        func numbers(_ values: [Int]) -> [NSNumber]? {
            values.isEmpty ? nil : values.map { NSNumber(value: $0) }
        }
        return EKRecurrenceRule(
            recurrenceWith: frequency, interval: max(repeats.interval, 1), daysOfTheWeek: days.isEmpty ? nil : days,
            daysOfTheMonth: numbers(repeats.daysOfMonth), monthsOfTheYear: numbers(repeats.monthsOfYear),
            weeksOfTheYear: numbers(repeats.weeksOfYear), daysOfTheYear: numbers(repeats.daysOfYear),
            setPositions: numbers(repeats.positions),
            end: repeats.until.map { EKRecurrenceEnd(end: $0) }
                ?? repeats.count.map { EKRecurrenceEnd(occurrenceCount: $0) })
    }
}

/// Between EventKit's event and FreeHold's, apart from what needs the store: its calendar and single dates.
public enum EventKitEvents {
    /// What the dates of a repeating event share. iOS marks a date that was changed by adding "/RID=" and a number.
    public static func series(_ externalIdentifier: String) -> String {
        externalIdentifier.components(separatedBy: "/RID=")[0]
    }

    public static func entry(of event: EKEvent) -> EventEntry {
        var entry = EventEntry(title: event.title ?? "", start: event.startDate, end: event.endDate)
        entry.isAllDay = event.isAllDay
        entry.timeZone = event.timeZone?.identifier
        entry.location = event.location ?? ""
        entry.notes = event.notes ?? ""
        entry.url = event.url?.absoluteString ?? ""
        entry.repeats = event.recurrenceRules?.first.map(EventKitRules.repeats)
        entry.alarms = alarms(of: event)
        // 0 is what an event has anyway, and -1 means the calendar does not say.
        let availability = event.availability.rawValue
        entry.availability = availability > 0 ? availability : nil
        if let place = event.structuredLocation, place.geoLocation != nil {
            entry.place = self.place(place)
        }
        if let attendees = event.attendees, !attendees.isEmpty {
            let names = attendees.compactMap { $0.name ?? $0.url.absoluteString.split(separator: ":").last.map(String.init) }
            entry.invited = names.sorted()
        }
        return entry
    }

    public static func alarms(of event: EKEvent) -> [EventEntry.Alarm]? {
        let alarms = (event.alarms ?? []).map { alarm in
            var kept =
                alarm.absoluteDate.map { EventEntry.Alarm(date: $0) }
                ?? EventEntry.Alarm(offset: alarm.relativeOffset)
            if alarm.proximity != .none, let place = alarm.structuredLocation {
                kept.place = self.place(place)
                kept.onArriving = alarm.proximity == .enter
            }
            return kept
        }
        // In one order, so that the same alarms make the same record.
        let ordered = alarms.sorted {
            ($0.offset ?? .infinity, $0.date ?? .distantPast) < ($1.offset ?? .infinity, $1.date ?? .distantPast)
        }
        return ordered.isEmpty ? nil : ordered
    }

    public static func alarms(_ kept: [EventEntry.Alarm]?) -> [EKAlarm]? {
        kept?.map { entry in
            let alarm = entry.date.map { EKAlarm(absoluteDate: $0) } ?? EKAlarm(relativeOffset: entry.offset ?? 0)
            if let place = entry.place {
                alarm.structuredLocation = structured(place)
                alarm.proximity = entry.onArriving == true ? .enter : .leave
            }
            return alarm
        }
    }

    /// Writes what `entry` says into the event. Its repeating is only set anew when it differs, as doing so forgets the
    /// single dates that were changed.
    public static func fill(_ event: EKEvent, from invitation: EventEntry) {
        let entry = invitation.withoutInvitations
        event.title = entry.title
        event.timeZone = entry.timeZone.flatMap(TimeZone.init(identifier:))
        event.isAllDay = entry.isAllDay
        event.startDate = entry.start
        event.endDate = entry.end
        // A place sets the location too, and without one the words alone are written.
        if let place = entry.place {
            event.structuredLocation = structured(place)
        } else {
            event.structuredLocation = nil
            event.location = entry.location.isEmpty ? nil : entry.location
        }
        event.notes = entry.notes.isEmpty ? nil : entry.notes
        event.url = entry.url.isEmpty ? nil : URL(string: entry.url)
        event.alarms = alarms(entry.alarms)
        if let availability = entry.availability.flatMap(EKEventAvailability.init(rawValue:)) {
            event.availability = availability
        }
        guard event.recurrenceRules?.first.map(EventKitRules.repeats) != entry.repeats else { return }
        event.recurrenceRules = entry.repeats.map { [EventKitRules.rule($0)] }
    }

    private static func place(_ location: EKStructuredLocation) -> EventEntry.Place {
        EventEntry.Place(
            title: location.title ?? "", latitude: location.geoLocation?.coordinate.latitude,
            longitude: location.geoLocation?.coordinate.longitude,
            radius: location.radius > 0 ? location.radius : nil)
    }

    private static func structured(_ place: EventEntry.Place) -> EKStructuredLocation {
        let location = EKStructuredLocation(title: place.title)
        if let latitude = place.latitude, let longitude = place.longitude {
            location.geoLocation = CLLocation(latitude: latitude, longitude: longitude)
        }
        location.radius = place.radius ?? 0
        return location
    }
}
#endif
