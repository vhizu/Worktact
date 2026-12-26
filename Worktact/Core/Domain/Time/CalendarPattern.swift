import Foundation

/// A finite set of local values, independent of effective dates, device zone,
/// consent to backfill history and the way a calendar is displayed.
enum CalendarPattern<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    case cycle(anchor: LocalDay, days: [Value])
    case weekly(mondayFirst: [Value])
    case manual([LocalDay: Value])

    enum PatternError: Error { case emptyCycle, incompleteWeek, invalidDate }

    func validate() throws {
        switch self {
        case .cycle(_, let days) where days.isEmpty: throw PatternError.emptyCycle
        case .weekly(let days) where days.count != 7: throw PatternError.incompleteWeek
        default: break
        }
    }

    func value(on day: LocalDay) throws -> Value? {
        try validate()
        switch self {
        case .cycle(let anchor, let days):
            guard let offset = anchor.distance(to: day) else { throw PatternError.invalidDate }
            let remainder = offset % days.count
            return days[remainder < 0 ? days.count + remainder : remainder]
        case .weekly(let week):
            guard let weekday = day.isoWeekday else { throw PatternError.invalidDate }
            return week[weekday - 1]
        case .manual(let dates):
            return dates[day]
        }
    }

    /// Walk only the requested civil range. The consumer can stop at any day.
    func forEachDay(in range: Range<LocalDay>, _ visit: (LocalDay, Value?) throws -> Bool) throws {
        try validate()
        var day = range.lowerBound
        while day < range.upperBound {
            guard try visit(day, value(on: day)) else { return }
            guard let next = day.adding(days: 1) else { throw PatternError.invalidDate }
            day = next
        }
    }
}
