import Foundation

/// The numbering matches Calendar.firstWeekday. This only controls how the
/// month is displayed. Shifts, payroll periods and cycle anchors use WorkCalendar.
enum WeekStart: Int, Codable, CaseIterable, Sendable {
    case sunday = 1, monday, tuesday, wednesday, thursday, friday, saturday

    func name(in locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let labels = calendar.standaloneWeekdaySymbols
        guard labels.indices.contains(rawValue - 1) else { return String(rawValue) }
        return labels[rawValue - 1]
    }

    static func choices(in calendar: Calendar) -> [WeekStart] {
        CalendarSlice.weekdayOrder(firstWeekday: calendar.firstWeekday).compactMap { WeekStart(rawValue: $0 + 1) }
    }
}

extension Preferences {
    func displayCalendar(_ system: Calendar) -> Calendar {
        guard let weekStart else { return system }
        var result = system
        result.firstWeekday = weekStart.rawValue
        return result
    }
}
