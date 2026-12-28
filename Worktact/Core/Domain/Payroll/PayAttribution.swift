import Foundation

/// Actual paid time in the selected currency. Unpriced gaps stay in
/// projection.actual.uncovered because no rule version owns those instants.
struct PayAttribution: Sendable {
    struct Row: Equatable, Sendable {
        let day: LocalDay
        let name: String
        let shift: UUID
        let version: UUID
        var milliseconds: Int64
        var timedGross: PayMoney?
        var shiftType: PayShiftIdentity = .untyped
    }

    let projection: PayProjection
    let rows: [Row]

    /// Label each type by its last name in this period. Individual rows
    /// retain the original snapshot. Names are never grouping keys.
    func typeNames(reserving none: String) -> [PayShiftIdentity: String] {
        var names = [PayShiftIdentity: String]()
        var codes = [PayShiftIdentity: String]()
        for row in rows {
            switch row.shiftType {
            case .untyped:
                names[.untyped] = none
                continue
            case .type(let id): codes[row.shiftType] = id.uuidString
            case .version(let id): codes[row.shiftType] = "V-" + id.uuidString
            }
            names[row.shiftType] = row.name
        }
        let locale = Locale(identifier: "en_US_POSIX")
        func key(_ label: String) -> String {
            label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .folding(options: [.caseInsensitive, .widthInsensitive], locale: locale)
        }
        let labels = Dictionary(grouping: names.keys, by: { key(names[$0] ?? "") })
        let prefixes = Dictionary(grouping: codes.values, by: { $0.prefix(8) })
        let reserved = labels.keys.contains { $0.hasPrefix("#") }
        for (id, code) in codes {
            guard let name = names[id] else { continue }
            let label = key(name)
            guard reserved || label.isEmpty || label == key(none) || labels[label]?.count != 1 else { continue }
            let short = code.prefix(8)
            names[id] = "#" + (prefixes[short]?.count == 1 ? String(short) : code) + " · " + name
        }
        return names
    }

    /// Includes gross adjustments. Never apportions a salary, piece, fixed
    /// payment or percentage of a subtotal across the individual shifts.
    let nonTimedGross: PayMoney?

    private struct DayShift: Hashable {
        let day: LocalDay
        let shift: UUID
    }

    init(page: PayPage) throws {
        // Period IDs survive both work corrections and retrospective rate changes.
        // Derive the total and all details from this one immutable read.
        let projection = try page.projection()
        self.projection = projection
        guard let calendar = page.window.calendar else { throw PayBook.Issue.unknownPeriod }
        let clock = try PayPostingTime.clock(calendar.zone)
        let currency = projection.bucket.currency
        var types = [UUID: PayShiftIdentity]()
        for fact in page.work.facts { types[fact.id] = fact.shiftType }
        var shifts: [(id: UUID, span: WorkInterval)] = []
        _ = try page.work.work(at: page.now) { origin, work, future in
            if !future, case .fact(let id) = origin { shifts.append((id, work.interval)) }
        }
        shifts.sort { $0.span.start < $1.span.start }
        var current = 0
        var civil: (day: LocalDay, span: WorkInterval)?
        var result: [Row] = []
        var totalTime: Int64 = 0
        var timed: PayNumber? = .zero

        // Components and their paid spans are chronological. The projection
        // has already clipped to civil coverage and removed unpaid breaks.
        for part in projection.actual.components {
            try Task.checkCancellation()
            let version = part.version
            guard version.rules.currency == currency else { throw PayBook.Issue.wrongCurrency }
            let expected = try Self.timedAmount(part.estimate)
            let inputs = page.book.factors(for: projection.bucket, version: version.id)?.value
            var prefix = try Prefix(version: version, eligibility: inputs?.eligibility(paid: part.paid) ?? [:])
            var positions: [DayShift: Int] = [:]

            for paid in part.paid.spans {
                var start = paid.start
                while start < paid.end {
                    try Task.checkCancellation()
                    while current < shifts.count, shifts[current].span.end <= start { current += 1 }
                    guard current < shifts.count, shifts[current].span.contains(start) else {
                        throw PayBook.Issue.stale
                    }
                    let shift = shifts[current]
                    if civil?.span.contains(start) != true { civil = try Self.day(at: start, clock: clock) }
                    guard let civil else { throw PayClock.Issue.unstableTime }
                    let end = min(paid.end, shift.span.end, civil.span.end)
                    guard let fragment = WorkInterval(start: start, end: end) else { throw PayClock.Issue.unstableTime }
                    let duration = try PayClock.instant(end) - PayClock.instant(start)
                    start = end
                    guard duration > 0 else { continue }

                    let key = DayShift(day: civil.day, shift: shift.id)
                    let position = positions[key] ?? result.count
                    if position == result.count {
                        positions[key] = position
                        let zero = PayMoney(amount: .zero, currency: currency)
                        result.append(Row(day: civil.day, name: page.labels[.fact(shift.id)] ?? "",
                                          shift: shift.id, version: version.id, milliseconds: 0,
                                          timedGross: expected == nil ? nil : zero,
                                          shiftType: types[shift.id] ?? .untyped))
                    }
                    totalTime += duration
                    result[position].milliseconds += duration
                    if let prior = result[position].timedGross {
                        let increment = try prefix.append(fragment)
                        result[position].timedGross = try PayMoney(amount: prior.amount.adding(increment), currency: currency)
                    }
                }
            }
            if let expected {
                guard prefix.rounded == expected else { throw PayBook.Issue.stale }
                timed = try timed?.adding(expected)
            } else {
                timed = nil
            }
        }
        guard totalTime == projection.actual.milliseconds else { throw PayBook.Issue.stale }
        rows = result
        if let gross = projection.actual.settlement.gross, let timed {
            nonTimedGross = try PayMoney(amount: gross.amount.subtracting(timed), currency: currency)
        } else {
            nonTimedGross = nil
        }
    }

    private static func day(at date: Date, clock: WorkCalendar) throws -> (LocalDay, WorkInterval) {
        // Foundation may round a subsecond instant into the following day.
        // A midnight rollback can give one day several disjoint spans.
        let second = Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.rounded(.down))
        guard let day = clock.localDay(containing: second),
              let span = try clock.coverage(from: day, through: day).spans.first(where: { $0.contains(date) })
        else { throw PayClock.Issue.unstableTime }
        return (day, span)
    }

    private static func timedAmount(_ estimate: PayEstimate) throws -> PayNumber? {
        var amount = PayNumber.zero
        for line in estimate.lines where line.group != .deduction {
            switch line.result {
            case .incomplete(.segments): return nil
            case .calculated(let value, .milliseconds): amount = try amount.adding(value.amount)
            default: break
            }
        }
        return amount
    }

    /// Maintain one running duration per rate. Each row receives the change
    /// in the rounded prefix, independent of how many earlier shifts exist.
    private struct Prefix {
        let version: PayTimeline.Version
        let index: PayIndex
        let eligibility: [PayMark: IntervalSet]
        private var offsets: [PayMark: Int] = [:]
        private var coverage = PayCoverage()
        private(set) var rounded = PayNumber.zero

        init(version: PayTimeline.Version, eligibility: [PayMark: IntervalSet]) throws {
            self.version = version
            self.index = try PayIndex(version.rules)
            self.eligibility = eligibility
        }

        mutating func append(_ span: WorkInterval) throws -> PayNumber {
            let windows = windows(in: span)
            let segments = try PayClock.segments(IntervalSet([span]), version: scoped(to: span), eligibility: windows)
            let extra = try index.coverage(segments)
            coverage.total += extra.total
            for (id, duration) in extra.eligible { coverage.eligible[id, default: 0] += duration }

            let rules = version.rules
            var next = PayNumber.zero
            for item in rules.bases {
                if case let .hourly(rate) = item.formula {
                    next = try next.adding(rules.rounding.line(rate.amount, times: Decimal(coverage.total), over: 3_600_000))
                }
            }
            for item in rules.additions {
                guard case let .premium(_, premium) = item.formula else { continue }
                let milliseconds = Decimal(coverage.eligible[item.id, default: 0])
                let line: PayNumber
                switch premium {
                case .hourly(let rate):
                    line = try rules.rounding.line(rate.amount, times: milliseconds, over: 3_600_000)
                case .percent(let percent, let source):
                    let rate = try index.hourlyRate(source)
                    line = try rules.rounding.line(rate.amount, times: milliseconds, percent.decimal, over: 360_000_000)
                }
                next = try next.adding(line)
            }
            let difference = try next.subtracting(rounded)
            rounded = next
            return difference
        }

        /// A threshold produces a window for each later paid span. Do not
        /// rescan all preceding windows on every shift or restart the threshold.
        private mutating func windows(in span: WorkInterval) -> [PayMark: IntervalSet] {
            var result: [PayMark: IntervalSet] = [:]
            for (mark, set) in eligibility {
                var i = offsets[mark, default: 0]
                while i < set.spans.count, set.spans[i].end <= span.start { i += 1 }
                offsets[mark] = i
                var matches: [WorkInterval] = []
                while i < set.spans.count, set.spans[i].start < span.end {
                    if let clipped = set.spans[i].intersection(span) { matches.append(clipped) }
                    i += 1
                }
                result[mark] = IntervalSet(matches)
            }
            return result
        }

        /// The rate zone can differ from the reporting zone. Restrict the
        /// calendar lookup to the few civil dates touched by this fragment.
        private func scoped(to span: WorkInterval) throws -> PayTimeline.Version {
            guard !version.specialDays.isEmpty else { return version }
            let clock = try PayPostingTime.clock(version.zone)
            let bounds = try clock.civilBounds(in: span)
            var dates = Set<LocalDay>()
            var date = bounds.lowerBound
            while date <= bounds.upperBound {
                if version.specialDays.contains(date) { dates.insert(date) }
                guard date < bounds.upperBound, let next = date.adding(days: 1) else { break }
                date = next
            }
            return PayTimeline.Version(id: version.id, effective: version.effective, rules: version.rules,
                                       zone: version.zone, night: version.night, specialDays: dates, labels: version.labels)
        }
    }
}
