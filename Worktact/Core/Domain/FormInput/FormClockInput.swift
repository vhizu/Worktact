import Foundation

/// Date and time fields are independent wall values. Only date-time fields are instants.
struct FormClockInput: Equatable, Sendable {
    let value: FormValue
    let zone: TimeZone
    let instant: Date

    private static let utc = TimeZone(secondsFromGMT: 0) ?? .gmt

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    static func seed(_ kind: FormField.Kind, now: Date, zone: TimeZone) -> FormValue? {
        guard now.timeIntervalSinceReferenceDate.isFinite else { return nil }
        let civil = calendar(zone).dateComponents([.era, .year, .month, .day, .hour, .minute, .second], from: now)
        switch kind {
        case .date:
            guard civil.era == 1, let year = civil.year, (1...9999).contains(year),
                  let month = civil.month, (1...12).contains(month), let day = civil.day,
                  (1...FormGregorian.monthLengths(year)[month - 1]).contains(day) else { return nil }
            return .date(year: year, month: month, day: day)
        case .time:
            guard let hour = civil.hour, let minute = civil.minute, let second = civil.second else { return nil }
            return .time(hour: hour, minute: minute, second: second)
        case .dateTime:
            return stamp(now, identifier: zone.identifier)
        default: return nil
        }
    }

    private static func stamp(_ date: Date, identifier: String) -> FormValue? {
        guard let seconds = Int64(exactly: date.timeIntervalSince1970.rounded(.down)),
              FormGregorian.instants.contains(seconds) else { return nil }
        return .dateTime(unixSeconds: seconds, zone: identifier)
    }

    init?(_ value: FormValue) {
        self.value = value
        let calendar = Self.calendar(Self.utc)
        switch value {
        case .date(let year, let month, let day):
            zone = Self.utc
            let parts = DateComponents(year: year, month: month, day: day)
            guard let date = calendar.date(from: parts),
                  Self.seed(.date, now: date, zone: zone) == value else { return nil }
            instant = date
        case .time(let hour, let minute, let second):
            zone = Self.utc
            let parts = DateComponents(year: 2000, month: 1, day: 1, hour: hour, minute: minute, second: second)
            guard let date = calendar.date(from: parts),
                  Self.seed(.time, now: date, zone: zone) == value else { return nil }
            instant = date
        case .dateTime(let seconds, let identifier):
            guard FormGregorian.instants.contains(seconds), TimeZone.supportsWorkIdentifier(identifier),
                  let original = TimeZone(identifier: identifier) else { return nil }
            zone = original
            instant = Date(timeIntervalSince1970: Double(seconds))
        default: return nil
        }
    }

    var seconds: Int { Self.calendar(zone).component(.second, from: instant) }

    /// The pickers run on UTC so a missing wall time remains selectable.
    /// Resolve the requested components in the stored zone only after editing.
    var face: Date { instant.addingTimeInterval(TimeInterval(zone.secondsFromGMT(for: instant))) }

    /// Apple's historical Gregorian cutover can display a different civil date.
    /// Keep the stored seconds and zone visible verbatim in that case.
    var supportsPicker: Bool {
        guard case .dateTime = value else { return true }
        let wall = face.timeIntervalSince1970
        return wall >= -12_219_292_800 && wall < 253_402_300_800
    }

    enum Part { case date, time }

    func replacing(_ part: Part, with selection: Date, seconds override: Int? = nil) -> FormValue? {
        guard supportsPicker else { return nil }
        let neutral = WorkCalendar(timeZone: .gmt)
        guard let day = neutral.localDay(containing: part == .date ? selection : face),
              let clock = neutral.wallTime(at: part == .time ? selection : face),
              let time = WallTime(hour: clock.hour, minute: clock.minute, second: override ?? seconds)
        else { return nil }
        switch value {
        case .date: return Self.seed(.date, now: selection, zone: Self.utc)
        case .time: return .time(hour: time.hour, minute: time.minute, second: time.second)
        case .dateTime(_, let identifier):
            guard day.year > 1582 || (day.year == 1582 && (day.month > 10 || (day.month == 10 && day.day >= 15)))
            else { return nil }
            let originalOffset = zone.secondsFromGMT(for: instant)
            let local = WorkCalendar(timeZone: zone)
            // A repeated wall time can lie outside the first contiguous civil
            // day. Preserve the current offset when it still maps exactly.
            if let midnight = try? neutral.dayInterval(on: day).start {
                let delta = time.hour * 3600 + time.minute * 60 + time.second - originalOffset
                let candidate = midnight.addingTimeInterval(TimeInterval(delta))
                if zone.secondsFromGMT(for: candidate) == originalOffset,
                   local.localDay(containing: candidate) == day, local.wallTime(at: candidate) == time {
                    return Self.stamp(candidate, identifier: identifier)
                }
            }
            guard let resolved = try? local.resolve(time, on: day) else { return nil }
            if let later = resolved.secondOccurrence,
               zone.secondsFromGMT(for: later) == zone.secondsFromGMT(for: instant) {
                return Self.stamp(later, identifier: identifier)
            }
            return Self.stamp(resolved.date, identifier: identifier)
        default: return nil
        }
    }

    func updating(_ date: Date, seconds override: Int? = nil) -> FormValue? {
        let second = override ?? seconds
        guard (0...59).contains(second) else { return nil }
        let minute = date.addingTimeInterval(Double(second - Self.calendar(zone).component(.second, from: date)))
        switch value {
        case .date: return Self.seed(.date, now: date, zone: zone)
        case .time: return Self.seed(.time, now: minute, zone: zone)
        case .dateTime(_, let identifier): return Self.stamp(minute, identifier: identifier)
        default: return nil
        }
    }

    /// Expose both occurrences of a repeated wall time. The hour can shift by 30 minutes.
    var alternate: FormValue? {
        guard case .dateTime(_, let identifier) = value else { return nil }
        let calendar = Self.calendar(zone)
        let units: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        let local = calendar.dateComponents(units, from: instant)
        let current = zone.secondsFromGMT(for: instant)
        for interval in [-86_400.0, 86_400.0] {
            let other = zone.secondsFromGMT(for: instant.addingTimeInterval(interval))
            guard other != current else { continue }
            let candidate = instant.addingTimeInterval(Double(current - other))
            if calendar.dateComponents(units, from: candidate) == local {
                return Self.stamp(candidate, identifier: identifier)
            }
        }
        return nil
    }
}
