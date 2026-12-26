import Foundation

/// A Gregorian civil date. A schedule pairs this value with its work time zone.
struct LocalDay: Hashable, Comparable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    init?(year: Int, month: Int, day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
              DateComponents(year: year, month: month, day: day).isValidDate(in: Self.civil)
        else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    /// A fixed zone isolates civil arithmetic from DST and skipped dates. These
    /// intermediate noon values never represent a shift boundary or stored anchor.
    private static let civil: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    func adding(days: Int) -> Self? {
        // Keep even untrusted offsets within the representable civil year range.
        guard (-3_660_000...3_660_000).contains(days),
              let noon = Self.civil.date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
              let result = Self.civil.date(byAdding: .day, value: days, to: noon)
        else { return nil }
        return Self(Self.civil.dateComponents([.era, .year, .month, .day], from: result))
    }

    init?(_ components: DateComponents) {
        guard components.era == 1, let year = components.year,
              let month = components.month, let day = components.day
        else { return nil }
        self.init(year: year, month: month, day: day)
    }
}

/// Local clock reading. Midnight belongs to the day explicitly supplied by the caller.
struct WallTime: Hashable, Sendable {
    let hour: Int
    let minute: Int
    let second: Int

    init?(hour: Int, minute: Int = 0, second: Int = 0) {
        guard (0..<24).contains(hour), (0..<60).contains(minute), (0..<60).contains(second)
        else { return nil }
        self.hour = hour
        self.minute = minute
        self.second = second
    }
}
