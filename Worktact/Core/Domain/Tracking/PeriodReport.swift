import Foundation

/// Sum disjoint calendar pages from the same read transaction. Elapsed time
/// is clipped on each side, but starts and leave reasons count just once.
struct PeriodReport: Equatable, Sendable {
    var plannedStarts = 0
    var actualStarts = 0
    var skipped = 0
    var daysOff = 0
    var planned: TimeInterval = 0
    var elapsed: TimeInterval = 0
    var recordedBreaks: TimeInterval = 0
    var worked: TimeInterval? = 0
    var outsidePlan: TimeInterval? = 0
    var nightWork: TimeInterval?
    var absences: [String:Int] = [:]
    var overlaps = false
    private(set) var overlappingFacts = false
    var hasWarnings = false

    var displayedWorkSeconds: TimeInterval? {
        ShiftDisplay.worked(elapsed: elapsed, rest: recordedBreaks, exact: worked, concurrent: overlappingFacts)
    }

    func displayedSubset(_ value: TimeInterval?) -> TimeInterval? {
        guard let value else { return nil }
        return value == worked ? displayedWorkSeconds : value.rounded(.down)
    }

    static func calculate(profile: UUID, zone: String, first: LocalDay, last: LocalDay, night: NightBand?,
                          page: (WorkInterval) throws -> TrackingPage) throws -> PeriodReport {
        guard first <= last, let tz = TimeZone(identifier: zone) else { throw PlanError.invalidRange }
        if let night, night.start == night.end { throw PlanError.invalidPeriod }
        let calendar = WorkCalendar(timeZone: tz)
        var report = PeriodReport(nightWork: night == nil ? nil : 0)
        var begin = first
        var timestamp: Date?
        while begin <= last {
            try Task.checkCancellation()
            let end = min(begin.adding(days: 27) ?? last, last)
            guard let distance = begin.distance(to: end) else { throw PlanError.invalidRange }
            let coverage = try calendar.coverage(from: begin, through: end)
            guard let range = coverage.envelope else { throw PlanError.invalidRange }
            let slice = try page(range)
            guard slice.range == range, timestamp == nil || timestamp == slice.asOf else { throw StoreFailure.stale }
            timestamp = slice.asOf
            let summary = try slice.summary(profile: profile, night: night, coverage: coverage)
            report.plannedStarts += summary.plan.starts
            report.actualStarts += summary.starts
            report.skipped += summary.skipped
            report.planned += summary.plan.seconds
            report.elapsed += summary.elapsed
            report.recordedBreaks += summary.recordedBreaks
            report.worked = combine(report.worked, summary.worked)
            report.nightWork = combine(report.nightWork, summary.nightWork)
            report.outsidePlan = combine(report.outsidePlan, summary.outsidePlan)
            if !summary.overlapping.isEmpty || !summary.plan.conflictIDs.isEmpty { report.overlaps = true }
            if !summary.overlapping.isEmpty { report.overlappingFacts = true }
            if !slice.plan.warnings.isEmpty { report.hasWarnings = true }
            for (id, reason) in slice.plan.absences where id.profile == profile {
                if case .rule(_, let day, _, _) = id.origin, begin <= day && day <= end {
                    report.absences[reason, default: 0] += 1
                }
            }
            let plans = slice.plan.periods.filter { $0.id.profile == profile }
            for n in 0...distance {
                guard let date = begin.adding(days: n) else { throw PlanError.invalidRange }
                let bounds = try calendar.coverage(from: date, through: date)
                if !bounds.spans.isEmpty && !plans.contains(where: { bounds.overlaps($0.span) }) { report.daysOff += 1 }
            }
            guard end < last, let next = end.adding(days: 1) else { break }
            begin = next
        }
        return report
    }

    private static func combine(_ a: TimeInterval?, _ b: TimeInterval?) -> TimeInterval? {
        guard let a, let b else { return nil }
        return a + b
    }
}
