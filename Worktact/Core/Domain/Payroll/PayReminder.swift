import Foundation

/// A reminder belongs to a pay schedule, not a posting. No amount, name,
/// purpose or payment state enters the system request identifier.
struct PayReminder: Sendable, Identifiable, Equatable {
    let profile: UUID
    let calendar: UUID
    let rule: UUID
    let due: LocalDay
    let fire: Date

    var id: String {
        "worktact.pay." + profile.uuidString + "." + calendar.uuidString + "." +
        rule.uuidString + ".\(due.year)-\(due.month)-\(due.day)"
    }

    struct Batch: Sendable, Equatable {
        enum Warning: Equatable, Sendable {
            case gap(UUID, LocalDay)
            case repeated(UUID, LocalDay, chosen: Date)
        }
        var requests: [PayReminder] = []
        var warnings: [Warning] = []
    }

    /// Walk candidate due days, not the interval from the original anchor.
    /// Several short periods can share the very same monthly payment date.
    /// Schedule only one generic alert per rule on such a day.
    static func project(_ calendar: PayPeriodCalendar, profile: UUID, now: Date,
                        until: Date, capacity: Int) throws -> Batch {
        guard capacity >= 0, let window = WorkInterval(start: now, end: until),
              window.seconds <= 366 * 86_400 else {
            throw PayPeriodCalendar.Problem.invalidDate
        }
        let rules = calendar.payments.filter { $0.reminder != nil }
        guard capacity > 0, !rules.isEmpty else { return Batch() }
        let clock = try PayPostingTime.clock(calendar.zone)
        let days = try clock.civilBounds(in: window)
        var day = days.lowerBound
        var batch = Batch()
        while day <= days.upperBound {
            try Task.checkCancellation()
            for rule in rules {
                guard let time = rule.reminder, try calendar.hasDueDate(rule, on: day) else { continue }
                do {
                    let moment = try clock.resolve(time, on: day)
                    guard moment.date > now && moment.date < until else { continue }
                    if moment.secondOccurrence != nil {
                        batch.warnings.append(.repeated(rule.id, day, chosen: moment.date))
                    }
                    batch.requests.append(Self(profile: profile, calendar: calendar.id, rule: rule.id,
                                               due: day, fire: moment.date))
                } catch WorkCalendar.ResolutionError.nonexistentTime {
                    // Warn only when the gap itself belongs to this horizon.
                    // Never use the adjusted instant to deliver an alert.
                    if let transition = try gap(on: day, time: time, zone: clock.timeZone),
                       transition > now, transition < until { batch.warnings.append(.gap(rule.id, day)) }
                } catch WorkCalendar.ResolutionError.nonexistentDay {
                    if days.lowerBound < day && day < days.upperBound { batch.warnings.append(.gap(rule.id, day)) }
                }
            }
            guard day < days.upperBound, let next = day.adding(days: 1) else { break }
            day = next
        }
        batch.requests.sort { $0.fire != $1.fire ? $0.fire < $1.fire : $0.id < $1.id }
        batch.requests = Array(batch.requests.prefix(capacity))
        return batch
    }

    /// Bracket the missing civil second using the actual offset on each
    /// side. A gap can start at midnight and be shorter than an hour.
    private static func gap(on day: LocalDay, time: WallTime, zone: TimeZone) throws -> Date? {
        let midnight = try WorkCalendar(timeZone: .gmt).dayInterval(on: day).start
        let desired = Int64(midnight.timeIntervalSinceReferenceDate)
            + Int64(time.hour * 3600 + time.minute * 60 + time.second)
        func instant(_ second: Int64) -> Date { Date(timeIntervalSinceReferenceDate: Double(second)) }
        func local(_ second: Int64) -> Int64 {
            second + Int64(zone.secondsFromGMT(for: instant(second)))
        }
        var lower = desired - 86_401
        var upper = desired + 86_401
        while upper - lower > 1 {
            let mid = lower + (upper - lower) / 2
            if local(mid) < desired { lower = mid }
            else { upper = mid }
        }
        guard local(lower) < desired, local(upper) > desired else { return nil }
        return instant(upper)
    }
}
