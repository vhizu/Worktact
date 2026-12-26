import Foundation

/// User-defined local time band. There is no implicit legal definition of night.
struct NightBand: Equatable, Codable, Sendable {
    let start: WallTime
    let end: WallTime

    func periods(in range: WorkInterval, calendar: WorkCalendar) throws -> IntervalSet {
        let lower = (start.hour,start.minute,start.second)
        let upper = (end.hour,end.minute,end.second)
        guard lower != upper else { throw PlanError.invalidPeriod }
        let offset = lower > upper ? 1 : 0
        guard let first = calendar.localDay(containing: range.start),
              let last = calendar.localDay(containing: range.end) else { throw PlanError.invalidRange }
        var day = first.adding(days: -offset) ?? first
        var intervals: [WorkInterval] = []
        while day <= last {
            try Task.checkCancellation()
            guard let endDay = day.adding(days: offset) else { throw PlanError.invalidRange }
            // A missing boundary can be ignored only when the local clock
            // places it wholly outside the page. Use instants for folds.
            if day == last {
                if let limit = try? calendar.resolve(start, on: day) {
                    if limit.date >= range.end { break }
                } else if let time = calendar.wallTime(at: range.end),
                          lower > (time.hour,time.minute,time.second) { break }
            }
            let before: Bool
            if endDay == first, let limit = try? calendar.resolve(end, on: endDay) {
                before = limit.date <= range.start
            } else if endDay == first, let time = calendar.wallTime(at: range.start) {
                before = upper <= (time.hour,time.minute,time.second)
            } else {
                before = endDay < first
            }
            if !before {
                let interval = try calendar.interval(on: day, start: start, end: end, endDayOffset: offset)
                if let clipped = interval.interval.intersection(range) { intervals.append(clipped) }
            }
            guard day < last, let next = day.adding(days: 1) else { break }
            day = next
        }
        return IntervalSet(intervals)
    }
}

struct WorkSummary: Equatable, Sendable {
    let plan: PlanSummary
    let shifts: Int
    let starts: Int
    let skipped: Int
    let elapsed: TimeInterval
    let recordedBreaks: TimeInterval
    let worked: TimeInterval?
    let nightWork: TimeInterval?
    /// Elapsed work outside planned time. Does not classify or price overtime.
    let outsidePlan: TimeInterval?
    let overlapping: Set<UUID>
    let needsCorrection: Set<UUID>

    var displayedWorkSeconds: TimeInterval? {
        ShiftDisplay.worked(elapsed: elapsed, rest: recordedBreaks, exact: worked, concurrent: !overlapping.isEmpty)
    }

    /// A bounded report for one profile. Each fact keeps its original work zone.
    /// Overlap is reported even when the union prevents double-counting seconds.
    init(profile: UUID, range: WorkInterval, plan window: PlanWindow, shifts items: [ActualShift],
         night: NightBand?, now: Date, coverage: IntervalSet? = nil) throws {
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw TrackingError.invalid }
        let included = coverage ?? IntervalSet([range])
        guard included.clipped(to: range) == included else { throw PlanError.invalidRange }
        let rows = window.periods.filter { $0.id.profile == profile }
        let plans = PlanWindow(periods: rows, absences: [:], warnings: [])
        plan = try plans.summary(in: included)
        let planned = IntervalSet(rows.map(\.span)).clipped(to: range)
        var ids: [UUID: ActualShift] = [:]
        var uniqueKeys = Set<OccurrenceKey>()
        var spans: [(UUID,WorkInterval)] = []
        var work: [WorkInterval] = []
        var breaks: [WorkInterval] = []
        var nights: [WorkInterval] = []
        var corrections = Set<UUID>()
        var startCount = 0
        var skippedCount = 0
        for shift in items where shift.profile == profile {
            if let prior = ids[shift.id] {
                guard prior == shift else { throw TrackingError.duplicate }
                continue
            }
            try shift.validate()
            ids[shift.id] = shift
            if let key = shift.planned?.id, !uniqueKeys.insert(key).inserted { throw TrackingError.duplicate }
            if shift.phase == .skipped {
                if let start = shift.planned?.span.start, included.contains(start) { skippedCount += 1 }
                continue
            }
            guard shift.modified <= now else { throw RestError.invalidTime }
            guard let full = shift.elapsed(at: now) else { continue }
            let pieces = included.clipped(to: full)
            guard let last = pieces.spans.last else { continue }
            spans += pieces.spans.map { (shift.id, $0) }
            if included.contains(full.start) { startCount += 1 }
            let bounds = try shift.bounds(at: now)
            let summary = try shift.rest.summary(in: bounds)
            if let pending = summary.needsCorrection, pending.start < last.end {
                corrections.insert(shift.id)
            }
            let sessionSpans = shift.rest.sessions.flatMap { rest -> [WorkInterval] in
                guard rest.end != nil || bounds.end == nil,
                      let span = WorkInterval(start: rest.start, end: rest.end ?? now) else { return [] }
                return pieces.clipped(to: span).spans
            }
            breaks += sessionSpans
            let net = pieces.excluding(IntervalSet(sessionSpans))
            work += net.spans
            if let night {
                guard let tz = TimeZone(identifier: shift.zone) else { throw PlanError.unknownZone }
                for clipped in pieces.spans {
                    let bands = try night.periods(in: clipped, calendar: WorkCalendar(timeZone: tz))
                    for band in bands.spans { nights += net.clipped(to: band).spans }
                }
            }
        }
        var concurrent = Set<UUID>()
        var open: [(UUID,WorkInterval)] = []
        for (id, span) in spans.sorted(by: { $0.1.start < $1.1.start }) {
            open.removeAll { $0.1.end <= span.start }
            if !open.isEmpty {
                concurrent.insert(id)
                concurrent.formUnion(open.map { $0.0 })
            }
            open.append((id,span))
        }
        let hours = IntervalSet(work)
        shifts = Set(spans.map { $0.0 }).count
        starts = startCount
        skipped = skippedCount
        elapsed = IntervalSet(spans.map { $0.1 }).seconds
        recordedBreaks = IntervalSet(breaks).seconds
        worked = corrections.isEmpty ? hours.seconds : nil
        outsidePlan = corrections.isEmpty ? hours.excluding(planned).seconds : nil
        nightWork = corrections.isEmpty && night != nil ? IntervalSet(nights).seconds : nil
        overlapping = concurrent
        needsCorrection = corrections
    }
}
