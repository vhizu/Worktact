import Foundation

/// Project explicitly supplied paid work into the calculator. A caller
/// reconciles actuals and forecasts separately. No persistence is involved.
struct PayClock: Sendable {
    enum Issue: Error, Equatable {
        case overlappingInputs, restOutsideWork, conflictingRest, reservedMark, unstableTime
        case missingEligibility(PayMark)
    }

    struct Rest: Sendable {
        let interval: WorkInterval
        let paid: Bool
    }

    struct Work: Sendable {
        let interval: WorkInterval
        let breaks: [Rest]
    }

    struct Portion: Equatable, Sendable {
        let slice: PayTimeline.Slice
        let segments: [PaySegment]
    }

    /// Keep disjoint time fragments in their civil period. A period-based
    /// component must be assessed once after accumulating all its segments.
    static func project(in period: PayPeriodCalendar.Period, timeline: PayTimeline, work: [Work],
                        eligibility: [PayMark: IntervalSet]) throws -> [Portion] {
        try period.coverage.spans.flatMap {
            try project(in: $0, timeline: timeline, work: work, eligibility: eligibility)
        }
    }

    /// The caller resolves overtime and custom eligibility from its explicit
    /// policies. Local night and special dates belong to the applied version.
    static func project(in period: WorkInterval, timeline: PayTimeline, work: [Work],
                        eligibility: [PayMark: IntervalSet]) throws -> [Portion] {
        try validateMarks(eligibility)
        let intervals = try paidTime(work)
        return try timeline.slices(in: period).map { slice in
            let paid = intervals.clipped(to: slice.interval)
            return try Portion(slice: slice, segments: segments(paid, version: slice.version, eligibility: eligibility))
        }
    }

    static func paidTime(_ work: [Work]) throws -> IntervalSet {
        var paid: [WorkInterval] = []
        var last: Date?
        for item in work.sorted(by: { $0.interval.start < $1.interval.start }) {
            try Task.checkCancellation()
            if let last, last > item.interval.start { throw Issue.overlappingInputs }
            last = item.interval.end
            var excluded: [WorkInterval] = []
            var previous: Date?
            for pause in item.breaks.sorted(by: { $0.interval.start < $1.interval.start }) {
                guard pause.interval.intersection(item.interval) == pause.interval else { throw Issue.restOutsideWork }
                if let previous, previous > pause.interval.start { throw Issue.conflictingRest }
                previous = pause.interval.end
                if !pause.paid { excluded.append(pause.interval) }
            }
            paid += IntervalSet([item.interval]).excluding(IntervalSet(excluded)).spans
        }
        return IntervalSet(paid)
    }

    static func segments(_ paid: IntervalSet, version: PayTimeline.Version?,
                         eligibility: [PayMark: IntervalSet]) throws -> [PaySegment] {
        try validateMarks(eligibility)
        var segments: [PaySegment] = []
        for span in paid.spans {
            try Task.checkCancellation()
            segments += try project(span, version: version, eligibility: eligibility)
        }
        return segments
    }

    private static func validateMarks(_ input: [PayMark: IntervalSet]) throws {
        for mark in input.keys {
            switch mark {
            case .night, .specialDay: throw Issue.reservedMark
            case .custom(let code):
                guard code.hasPayLabel, code == code.trimmingCharacters(in: .whitespacesAndNewlines) else {
                    throw PayError.invalidCode
                }
            case .overtime: break
            }
        }
    }

    private struct Change {
        var entering = Set<PayMark>()
        var leaving = Set<PayMark>()
    }

    private static func project(_ span: WorkInterval, version: PayTimeline.Version?,
                                eligibility: [PayMark: IntervalSet]) throws -> [PaySegment] {
        var events: [Date: Change] = [span.start: Change(), span.end: Change()]
        func mark(_ key: PayMark, _ periods: IntervalSet) {
            for time in periods.clipped(to: span).spans {
                events[time.start, default: Change()].entering.insert(key)
                events[time.end, default: Change()].leaving.insert(key)
            }
        }
        for (key, windows) in eligibility { mark(key, windows) }
        if let version {
            var requiresNight = false
            for component in version.rules.additions {
                guard case .premium(let marks, _) = component.formula else { continue }
                if marks.contains(.night) { requiresNight = true }
                for key in marks where key != .night && key != .specialDay && eligibility[key] == nil {
                    throw Issue.missingEligibility(key)
                }
            }
            guard let zone = TimeZone(identifier: version.zone) else { throw Issue.unstableTime }
            let clock = WorkCalendar(timeZone: zone)
            if requiresNight, let band = version.night { try mark(.night, band.periods(in: span, calendar: clock)) }
            if !version.specialDays.isEmpty {
                guard let first = clock.localDay(containing: span.start),
                      let last = clock.localDay(containing: span.end) else { throw Issue.unstableTime }
                let from = min(first, last).adding(days: -1) ?? min(first, last)
                let through = max(first, last).adding(days: 1) ?? max(first, last)
                let dates = try version.specialDays.filter { from <= $0 && $0 <= through }
                    .flatMap { try clock.coverage(from: $0, through: $0).spans }
                mark(.specialDay, IntervalSet(dates))
            }
        }

        // Quantize each shared boundary once, never each duration. Adjacent
        // fragments telescope even across period and rate changes.
        var cursor = try instant(span.start)
        var active = Set<PayMark>()
        var output: [PaySegment] = []
        for (date, event) in events.sorted(by: { $0.key < $1.key }) {
            let boundary = try instant(date)
            let (length, overflow) = boundary.subtractingReportingOverflow(cursor)
            guard !overflow, length >= 0 else { throw Issue.unstableTime }
            if length > 0 { output.append(PaySegment(milliseconds: length, marks: active)) }
            active.subtract(event.leaving)
            active.formUnion(event.entering)
            cursor = boundary
        }
        return output
    }

    static func instant(_ date: Date) throws -> Int64 {
        let ticks = (date.timeIntervalSinceReferenceDate * 1000).rounded(.toNearestOrEven)
        guard let value = Int64(exactly: ticks) else { throw Issue.unstableTime }
        return value
    }
}
