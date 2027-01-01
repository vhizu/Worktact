import Foundation

/// App display preferences. Do not use these to parse saved values,
/// define pay periods, choose a currency or convert user-defined units.
struct RegionalPreferences: Codable, Equatable, Sendable {
    enum DateOrder: String, CaseIterable, Codable, Sendable { case system, dayFirst, monthFirst, yearFirst }
    enum Clock: String, CaseIterable, Codable, Sendable { case system, twelve, twentyFour }
    enum Units: String, CaseIterable, Codable, Sendable { case system, metric, british, american }

    var order: DateOrder = .system
    var clock: Clock = .system
    var units: Units = .system

    init() {}

    /// Only three closed choices are persisted. Never store an iOS region,
    /// profile identifier, formatted example or any user-entered string.
    init(stored: String) {
        guard stored.utf8.count < 64 else { return }
        let parts = stored.components(separatedBy: ".")
        guard parts.count == 4, parts[0] == "v1",
              let order = DateOrder(rawValue: parts[1]),
              let clock = Clock(rawValue: parts[2]),
              let units = Units(rawValue: parts[3]) else { return }
        self.order = order
        self.clock = clock
        self.units = units
    }

    var stored: String {
        self == Self() ? "" : ["v1", order.rawValue, clock.rawValue, units.rawValue].joined(separator: ".")
    }

    func displayLocale(_ system: Locale) -> Locale {
        guard clock != .system || units != .system else { return system }
        var value = Locale.Components(locale: system)
        switch clock {
        case .system: value.hourCycle = system.hourCycle
        case .twelve: value.hourCycle = .oneToTwelve
        case .twentyFour: value.hourCycle = .zeroToTwentyThree
        }
        switch units {
        case .system: value.measurementSystem = system.measurementSystem
        case .metric: value.measurementSystem = .metric
        case .british: value.measurementSystem = .uk
        case .american: value.measurementSystem = .us
        }
        value.firstDayOfWeek = system.firstDayOfWeek
        return Locale(components: value)
    }
}

/// Keep the date and the time in the same zone, including repeated hours.
/// The explicit numeric formats refer to the Gregorian calendar used for
/// work dates. Native pickers still operate on the original Date values.
struct RegionalDisplay: Equatable, Sendable {
    let choices: RegionalPreferences
    let locale: Locale

    init(_ choices: RegionalPreferences = .init(), system: Locale = .current) {
        self.choices = choices
        locale = choices.displayLocale(system)
    }

    func numericDate(_ date: Date, zone: TimeZone) -> String? {
        guard choices.order != .system else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.era, .year, .month, .day], from: date)
        guard parts.era == 1, let y = parts.year, let m = parts.month, let d = parts.day else { return nil }
        switch choices.order {
        case .system: return nil
        case .dayFirst: return String(format: "%02d.%02d.%04d", d, m, y)
        case .monthFirst: return String(format: "%02d/%02d/%04d", m, d, y)
        case .yearFirst: return String(format: "%04d-%02d-%02d", y, m, d)
        }
    }

    func stamp(_ instant: Date, zone: String, exact: Bool = false, fractions: Bool = false) -> String {
        let tz = TimeZone(identifier: zone) ?? .gmt
        let calendar = WorkCalendar(timeZone: tz)
        var repeated = false
        if let day = calendar.localDay(containing: instant), let time = calendar.wallTime(at: instant),
           let resolved = try? calendar.resolve(time, on: day) {
            repeated = resolved.secondOccurrence != nil
        }
        let seconds = instant.timeIntervalSinceReferenceDate
        return date(instant, zone: tz, time: exact ? .standard : .shortened, offset: repeated,
                    fractions: exact && fractions && seconds.rounded(.down) != seconds)
    }

    func interval(_ span: WorkInterval, zone: String, exact: Bool = false, fractions: Bool = false) -> String {
        stamp(span.start, zone: zone, exact: exact, fractions: fractions) + " – " +
        stamp(span.end, zone: zone, exact: exact, fractions: fractions)
    }

    func date(_ instant: Date, zone: TimeZone, time: Date.FormatStyle.TimeStyle = .omitted,
              offset: Bool = false, fractions: Bool = false, calendar: Calendar = .current) -> String {
        let numeric = numericDate(instant, zone: zone)
        if let numeric, time == .omitted { return numeric }
        var style = Date.FormatStyle(date: numeric == nil ? .abbreviated : .omitted,
                                     time: time, locale: locale, calendar: calendar, timeZone: zone)
        if time != .omitted, choices.clock == .twentyFour {
            style = style.hour(.twoDigits(amPM: .omitted))
        }
        if fractions { style = style.secondFraction(.fractional(3)) }
        if offset { style = style.timeZone(.iso8601(.short)) }
        return (numeric.map { $0 + " · " } ?? "") + instant.formatted(style)
    }
}
