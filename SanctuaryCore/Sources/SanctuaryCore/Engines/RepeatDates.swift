import Foundation

/// The dates a repeating event has, for telling which of them were cancelled: iOS only says which are left.
public enum RepeatDates {
    /// The starts from `start` to `end`. Nil for a kind of rule that is not worked out here.
    public static func starts(
        of rule: EventEntry.Repeat, from start: Date, through end: Date, calendar: Calendar
    ) -> [Date]? {
        guard rule.weeksOfYear.isEmpty, rule.daysOfYear.isEmpty else { return nil }
        let unit: Calendar.Component =
            switch rule.frequency {
            case .daily: .day
            case .weekly: .weekOfYear
            case .monthly: .month
            case .yearly: .year
            }
        guard let first = calendar.dateInterval(of: unit, for: start)?.start else { return nil }
        let time = calendar.dateComponents([.hour, .minute, .second], from: start)
        let last = min(end, rule.until ?? end)
        var starts: [Date] = []
        for index in 0..<100_000 {
            guard let period = calendar.date(byAdding: unit, value: index * max(rule.interval, 1), to: first),
                period <= last, let interval = calendar.dateInterval(of: unit, for: period)
            else { break }
            var days: [Date] = []
            var day = interval.start
            while day < interval.end {
                if matches(day, rule, start: start, calendar: calendar) {
                    days.append(day)
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
            if !rule.positions.isEmpty {
                days = days.enumerated().filter { position, _ in
                    rule.positions.contains(position + 1) || rule.positions.contains(position - days.count)
                }.map(\.element)
            }
            for day in days {
                guard
                    let date = calendar.date(
                        bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: time.second ?? 0, of: day),
                    date >= start
                else { continue }
                if date > last || starts.count == rule.count { return starts }
                starts.append(date)
            }
        }
        return starts
    }

    private static func matches(_ day: Date, _ rule: EventEntry.Repeat, start: Date, calendar: Calendar) -> Bool {
        let parts = calendar.dateComponents([.month, .day, .weekday], from: day)
        let first = calendar.dateComponents([.month, .day, .weekday], from: start)
        let month = parts.month ?? 0
        let date = parts.day ?? 0
        let length = calendar.range(of: .day, in: .month, for: day)?.count ?? 31

        if !rule.monthsOfYear.isEmpty, !rule.monthsOfYear.contains(month) { return false }
        if rule.frequency == .yearly, rule.monthsOfYear.isEmpty, month != first.month { return false }
        if !rule.daysOfMonth.isEmpty, !rule.daysOfMonth.contains(date),
            !rule.daysOfMonth.contains(date - length - 1) {
            return false
        }
        if !rule.weekdays.isEmpty {
            return rule.weekdays.enumerated().contains { position, weekday in
                let number = position < rule.weekNumbers.count ? rule.weekNumbers[position] : 0
                return weekday == parts.weekday
                    && (number == 0 || number == (date - 1) / 7 + 1 || number == -((length - date) / 7 + 1))
            }
        }
        // With nothing said about the day, it is the one the event started on.
        switch rule.frequency {
        case .daily: return true
        case .weekly: return parts.weekday == first.weekday
        case .monthly, .yearly: return !rule.daysOfMonth.isEmpty || date == first.day
        }
    }

    /// The dates of the series that are gone: in the rule, within the span that was looked at, and neither there nor
    /// changed. None when the rule and what is there do not agree, so that nothing is cancelled by a mistake.
    public static func cancelled(
        of rule: EventEntry.Repeat, from start: Date, present: [Date], between: ClosedRange<Date>, calendar: Calendar
    ) -> [Date] {
        guard let expected = starts(of: rule, from: start, through: between.upperBound, calendar: calendar) else {
            return []
        }
        let day = { (date: Date) in calendar.startOfDay(for: date) }
        let there = Set(present.map(day))
        let known = Set(expected.map(day))
        guard there.allSatisfy({ known.contains($0) || $0 > day(between.upperBound) }) else { return [] }
        return expected.filter { between.contains($0) && !there.contains(day($0)) }
    }
}
