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
            ), bounds.contains(date), calendar.date(date, matchesComponents: components),
               localDay(containing: date) == day
            else { return nil }
            return date
        }

        var matches = [match(.first), match(.last)].compactMap { $0 }
        // Foundation may return the same instant for both policies when the
        // clock rolls back by half an hour. Test the actual offsets on each
        // side of the transition and round-trip the local clock explicitly.
        let before = timeZone.secondsFromGMT(for: bounds.start)
        let after = timeZone.secondsFromGMT(for: bounds.end.addingTimeInterval(-1))
        // Some historical zones used offsets containing seconds, which can
        // also produce no strict matches on an otherwise ordinary day.
        // A rollback just after midnight may repeat the preceding date outside
        // Foundation's first contiguous day interval. Check neighbouring offsets.
        let tomorrow = timeZone.secondsFromGMT(for: bounds.end.addingTimeInterval(86400))
        let yesterday = timeZone.secondsFromGMT(for: bounds.start.addingTimeInterval(-86400))
        if before != after || after != tomorrow || before != yesterday || matches.isEmpty {
            var neutral = calendar
            neutral.timeZone = .gmt
            let civil = DateComponents(year: day.year, month: day.month, day: day.day,
                                       hour: time.hour, minute: time.minute, second: time.second)
            guard let wall = neutral.date(from: civil) else { throw ResolutionError.nonexistentTime(day, time) }
            for offset in Set([before, after, tomorrow, yesterday]) {
                let candidate = wall.addingTimeInterval(TimeInterval(-offset))
                if wallTime(at: candidate) == time, localDay(containing: candidate) == day {
                    matches.append(candidate)
                }
            }
        }
        guard let first = matches.min() else { throw ResolutionError.nonexistentTime(day, time) }
        let last = matches.max()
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
