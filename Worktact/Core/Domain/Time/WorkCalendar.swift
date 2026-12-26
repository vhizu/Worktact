import Foundation

/// Interprets schedule inputs in a single, stable work time zone.
struct WorkCalendar: Sendable {
    enum ResolutionError: Error, Equatable {
        case nonexistentDay(LocalDay)
        case nonexistentTime(LocalDay, WallTime)
        case invalidDayOffset
        case invalidInterval
    }

    struct ResolvedTime: Equatable, Sendable {
        let date: Date
        /// Present when the clock repeats. Expose this to the editor for a warning.
        let secondOccurrence: Date?
    }

    struct ResolvedInterval: Equatable, Sendable {
        let interval: WorkInterval
        let secondStart: Date?
        let secondEnd: Date?
    }

    private let calendar: Calendar
    var timeZone: TimeZone { calendar.timeZone }

    init(timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone == .autoupdatingCurrent ? .current : timeZone
        self.calendar = calendar
    }

    func localDay(containing instant: Date) -> LocalDay? {
        guard instant.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return LocalDay(calendar.dateComponents([.era, .year, .month, .day], from: instant))
    }

    func wallTime(at instant: Date) -> WallTime? {
        guard instant.timeIntervalSinceReferenceDate.isFinite else { return nil }
        let parts = calendar.dateComponents([.hour, .minute, .second], from: instant)
        guard let hour = parts.hour, let minute = parts.minute, let second = parts.second else { return nil }
        return WallTime(hour: hour, minute: minute, second: second)
    }

    /// Calendar conversion can round the immediately preceding floating-point
    /// instant back to midnight. Compare against the real civil boundary.
    func lastDay(in range: WorkInterval) throws -> LocalDay {
        guard let endDay = localDay(containing: range.end) else { throw ResolutionError.invalidInterval }
        let endStart = try dayInterval(on: endDay).start
        if endStart < range.end { return endDay }
        guard let previous = localDay(containing: endStart.addingTimeInterval(-1)) else {
            throw ResolutionError.invalidInterval
        }
        return previous
    }

    /// The first valid instant may be later than midnight. Reject a whole
    /// missing day instead of silently moving it to a neighbouring date.
    func dayInterval(on day: LocalDay) throws -> WorkInterval {
        let components = DateComponents(year: day.year, month: day.month, day: day.day)
        guard let instant = calendar.date(from: components),
              localDay(containing: instant) == day,
              let bounds = calendar.dateInterval(of: .day, for: instant),
              let interval = WorkInterval(start: bounds.start, end: bounds.end)
        else { throw ResolutionError.nonexistentDay(day) }
        return interval
    }

    /// DST policy for both boundaries: reject gaps, choose the earlier instant
    /// in a fold and retain the alternative. Never carry a missing time forward.
    func resolve(_ time: WallTime, on day: LocalDay) throws -> ResolvedTime {
        let bounds = try dayInterval(on: day)
        let components = DateComponents(hour: time.hour, minute: time.minute, second: time.second)
        func match(_ policy: Calendar.RepeatedTimePolicy) -> Date? {
            guard let date = calendar.nextDate(
                after: bounds.start.addingTimeInterval(-1),
                matching: components,
                matchingPolicy: .strict,
                repeatedTimePolicy: policy,
                direction: .forward
            ), bounds.contains(date), calendar.date(date, matchesComponents: components)
            else { return nil }
            return date
        }

        guard let first = match(.first) else { throw ResolutionError.nonexistentTime(day, time) }
        let last = match(.last)
        return ResolvedTime(date: first, secondOccurrence: last == first ? nil : last)
    }

    /// The day offset is explicit even for same-day and overnight work.
    func interval(
        on day: LocalDay,
        start: WallTime,
        end: WallTime,
        endDayOffset: Int
    ) throws -> ResolvedInterval {
        guard endDayOffset >= 0, let endDay = day.adding(days: endDayOffset)
        else { throw ResolutionError.invalidDayOffset }
        let lower = try resolve(start, on: day)
        let upper = try resolve(end, on: endDay)
        guard let interval = WorkInterval(start: lower.date, end: upper.date)
        else { throw ResolutionError.invalidInterval }
        return ResolvedInterval(
            interval: interval,
            secondStart: lower.secondOccurrence,
            secondEnd: upper.secondOccurrence
        )
    }
}
