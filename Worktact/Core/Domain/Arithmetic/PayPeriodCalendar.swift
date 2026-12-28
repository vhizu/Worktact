import Foundation

/// Boundaries belong to a specific work zone. An immutable configuration
/// identity plus the start day identifies a period independently of the UI.
struct PayPeriodCalendar: Identifiable, Sendable, Equatable, Codable {
    enum Problem: Error, Equatable { case invalidRule, invalidZone, invalidDate, invalidPayment, wrongPeriod }
    enum Scheme: Codable, Equatable, Sendable {
        /// In shorter months, use the last day without drifting subsequent months.
        case monthly(startDay: Int)
        case repeatingDays(anchor: LocalDay, length: Int)
        /// The last day is included. Instants outside the range have no period.
        case custom(first: LocalDay, last: LocalDay)
    }

    struct Period: Equatable, Sendable {
        let calendar: UUID
        let first: LocalDay
        let last: LocalDay
        /// Only for reading candidate rows. Use coverage when assigning money.
        let range: WorkInterval
        let coverage: IntervalSet
    }

    let id: UUID
    let zone: String
    let scheme: Scheme
    let payments: [PayDueRule]

    init(id: UUID, zone: String, scheme: Scheme, payments: [PayDueRule]) throws {
        guard TimeZone.supportsWorkIdentifier(zone), let tz = TimeZone(identifier: zone) else {
            throw Problem.invalidZone
        }
        let clock = WorkCalendar(timeZone: tz)
        switch scheme {
        case .monthly(let startDay):
            guard (1...31).contains(startDay) else { throw Problem.invalidRule }
        case let .repeatingDays(anchor, length):
            guard length > 0, length <= 3_660_000, anchor.adding(days: length - 1) != nil
            else { throw Problem.invalidRule }
            _ = try clock.dayInterval(on: anchor)
        case let .custom(first, last):
            guard first <= last else { throw Problem.invalidRule }
            // A skipped boundary is valid only if the date range contains
            // real time. Do not shift any date or reminder into another day.
            for edge in [first, last] {
                do { _ = try clock.dayInterval(on: edge) }
                catch WorkCalendar.ResolutionError.nonexistentDay {
                    guard first < last, let adjacent = edge.adding(days: edge == first ? 1 : -1) else {
                        throw WorkCalendar.ResolutionError.nonexistentDay(edge)
                    }
                    _ = try clock.dayInterval(on: adjacent)
                }
            }
        }
        var seen = Set<UUID>()
        for payment in payments {
            guard seen.insert(payment.id).inserted, payment.label.hasPayLabel else { throw Problem.invalidPayment }
            switch payment.date {
            case .relative(_, let days):
                guard (-3_660_000...3_660_000).contains(days) else { throw Problem.invalidPayment }
            case let .month(_, offset, day):
                guard (-119_987...119_987).contains(offset), (1...31).contains(day) else {
                    throw Problem.invalidPayment
                }
            }
        }
        self.id = id
        self.zone = zone
        self.scheme = scheme
        self.payments = payments
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: values.decode(UUID.self, forKey: .id), zone: values.decode(String.self, forKey: .zone),
                      scheme: values.decode(Scheme.self, forKey: .scheme),
                      payments: values.decode([PayDueRule].self, forKey: .payments))
    }

    private func clock() throws -> WorkCalendar {
        guard let tz = TimeZone(identifier: zone) else { throw Problem.invalidZone }
        return WorkCalendar(timeZone: tz)
    }

    func period(containing instant: Date) throws -> Period? {
        let calendar = try clock()
        guard let day = calendar.localDay(containing: instant) else { throw Problem.invalidDate }
        guard let result = try period(including: day) else { return nil }
        guard result.coverage.contains(instant) else { throw Problem.invalidDate }
        return result
    }

    /// A nominal boundary can be a skipped civil date. Keep the original
    /// label as the ledger key and resolve the period's complete preimage.
    func period(including day: LocalDay) throws -> Period? {
        let calendar = try clock()
        guard let (first, last) = try boundaries(containing: day) else { return nil }
        let coverage = try calendar.coverage(from: first, through: last)
        guard let range = coverage.envelope else { throw WorkCalendar.ResolutionError.nonexistentDay(day) }
        return Period(calendar: id, first: first, last: last, range: range, coverage: coverage)
    }

    private func boundaries(containing day: LocalDay) throws -> (LocalDay, LocalDay)? {
        let first: LocalDay
        let last: LocalDay
        switch scheme {
        case .monthly(let start):
            let current = try Self.date(near: day, offset: 0, day: start)
            let month = current <= day ? 0 : -1
            first = try Self.date(near: day, offset: month, day: start)
            let next = try Self.date(near: day, offset: month + 1, day: start)
            guard let final = next.adding(days: -1) else { throw Problem.invalidDate }
            last = final
        case let .repeatingDays(anchor, length):
            guard let distance = anchor.distance(to: day) else { throw Problem.invalidDate }
            let position = ((distance % length) + length) % length
            guard let start = day.adding(days: -position),
                  let final = start.adding(days: length - 1) else { throw Problem.invalidDate }
            first = start
            last = final
        case let .custom(begin, end):
            guard begin <= day && day <= end else { return nil }
            first = begin
            last = end
        }
        return (first, last)
    }

    /// Reverse the due rule to find an applicable period boundary. This
    /// works even if the originating period lies far outside the horizon.
    func hasDueDate(_ rule: PayDueRule, on day: LocalDay) throws -> Bool {
        func isEdge(_ candidate: LocalDay, _ edge: PayDueRule.Edge) throws -> Bool {
            // A reverse lookup can cross the representable years even for
            // valid forward rules. Such a date has no originating period.
            guard let (first, last) = try? boundaries(containing: candidate),
                  candidate == (edge == .first ? first : last) else { return false }
            // An entire civil day can be absent. A longer period may still
            // exist even if its first or last nominal day was skipped.
            if first == last { return try !clock().coverage(from: first, through: last).spans.isEmpty }
            return true
        }
        switch rule.date {
        case let .relative(edge, days):
            guard (-3_660_000...3_660_000).contains(days) else { throw Problem.invalidPayment }
            guard let candidate = day.adding(days: -days) else { return false }
            return try isEdge(candidate, edge)
        case let .month(edge, offset, number):
            guard (-119_987...119_987).contains(offset), (1...31).contains(number) else { throw Problem.invalidPayment }
            guard try Self.date(near: day, offset: 0, day: number) == day,
                  let first = try? Self.date(near: day, offset: -offset, day: 1) else { return false }
            var candidate = first
            while candidate.month == first.month {
                if try isEdge(candidate, edge) { return true }
                guard let next = candidate.adding(days: 1) else { break }
                candidate = next
            }
            return false
        }
    }

    func dueDates(for period: Period) throws -> [PayDueRule.Occurrence] {
        guard period.calendar == id, try self.period(containing: period.range.start) == period else {
            throw Problem.wrongPeriod
        }
        let calendar = try clock()
        return try payments.map { payment in
            func base(_ edge: PayDueRule.Edge) -> LocalDay { edge == .first ? period.first : period.last }
            let date: LocalDay
            switch payment.date {
            case let .relative(edge, days):
                guard let day = base(edge).adding(days: days) else { throw Problem.invalidDate }
                date = day
            case let .month(edge, offset, day):
                date = try Self.date(near: base(edge), offset: offset, day: day)
            }
            _ = try calendar.dayInterval(on: date)
            let reminder = try payment.reminder.map { try calendar.resolve($0, on: date) }
            return PayDueRule.Occurrence(rule: payment.id, due: date, reminder: reminder?.date,
                                         alternative: reminder?.secondOccurrence)
        }
    }

    private static func date(near reference: LocalDay, offset: Int, day: Int) throws -> LocalDay {
        let index = (reference.year - 1) * 12 + reference.month - 1 + offset
        guard (0..<(9999 * 12)).contains(index) else { throw Problem.invalidDate }
        let year = index / 12 + 1
        let month = index % 12 + 1
        if let date = LocalDay(year: year, month: month, day: day) { return date }
        if day > 28 {
            for number in (28..<day).reversed() {
                if let date = LocalDay(year: year, month: month, day: number) { return date }
            }
        }
        throw Problem.invalidDate
    }
}

struct PayDueRule: Identifiable, Sendable, Codable, Equatable {
    enum Edge: String, Codable, Sendable { case first, last }
    enum Due: Codable, Equatable, Sendable {
        case relative(to: Edge, days: Int)
        case month(of: Edge, offset: Int, day: Int)
    }
    struct Occurrence: Equatable, Sendable {
        let rule: UUID
        let due: LocalDay
        let reminder: Date?
        let alternative: Date?
    }

    let id: UUID
    let label: String
    let date: Due
    let reminder: WallTime?
}
