import Foundation

struct CalendarSlice: Sendable {
    let page: TrackingPage
    let days: [PlanDay]
    let ids: Set<UUID>
    let zone: String
    let coverage: IntervalSet

    /// ISO weekday numbers stay in the weekly rule. Only the column order
    /// follows Calendar.firstWeekday, where Sunday has index one.
    static func weekdayOrder(firstWeekday: Int) -> [Int] {
        let first = (1...7).contains(firstWeekday) ? firstWeekday - 1 : 0
        return (0..<7).map { (first + $0) % 7 }
    }

    func isRestDay(_ day: PlanDay) -> Bool {
        guard day.bounds != nil, day.periods.isEmpty, changes(on: day).isEmpty else { return false }
        return ids.contains { page.plan.restDays[$0]?.contains(day.id) == true }
    }

    static func month(of date: Date, in zone: String) throws -> WorkInterval {
        guard let range = try monthCoverage(of: date, in: zone).envelope else { throw PlanError.invalidRange }
        return range
    }

    static func monthCoverage(of date: Date, in zone: String) throws -> IntervalSet {
        guard let tz = TimeZone(identifier: zone) else { throw PlanError.unknownZone }
        let clock = WorkCalendar(timeZone: tz)
        guard let day = clock.localDay(containing: date),
              let first = LocalDay(year: day.year, month: day.month, day: 1),
              let count = (28...31).last(where: { LocalDay(year: day.year, month: day.month, day: $0) != nil }),
              let last = LocalDay(year: day.year, month: day.month, day: count)
        else { throw PlanError.invalidRange }
        return try clock.coverage(from: first, through: last)
    }

    init(page: TrackingPage, ids: Set<UUID>, zone: String) throws {
        guard let tz = TimeZone(identifier: zone) else { throw PlanError.unknownZone }
        let calendar = WorkCalendar(timeZone: tz)
        coverage = try Self.monthCoverage(of: page.range.start, in: zone)
        guard let first = calendar.localDay(containing: page.range.start),
              coverage.envelope == page.range else { throw PlanError.invalidRange }
        self.page = page
        self.ids = ids
        self.zone = zone
        let shown = PlanWindow(periods: page.plan.periods.filter { ids.contains($0.id.profile) },
                               absences: page.plan.absences.filter { ids.contains($0.key.profile) },
                               warnings: page.plan.warnings)
        days = try shown.month(containing: first, zone: zone)
    }

    /// List pages own starts. Overnight continuations remain visible in
    /// individual day details without becoming a second upcoming shift.
    func starts(upcomingFrom cutoff: Date?) -> [PlannedPeriod] {
        let linked = Set(page.shifts.compactMap { $0.planned?.id })
        return page.plan.periods.filter { item in
            guard ids.contains(item.id.profile), coverage.contains(item.span.start) else { return false }
            guard let cutoff else { return true }
            return item.span.start >= cutoff && !linked.contains(item.id)
        }
    }

    func facts(on day: PlanDay) -> [ActualShift] {
        page.actuals(in: day.coverage).filter { ids.contains($0.profile) }
    }

    func changes(on day: PlanDay) -> [PlanChange] {
        page.exceptions.filter { change in
            guard ids.contains(change.id.profile) else { return false }
            if case .rule(_, let date, _, _) = change.id.origin, date == day.id { return true }
            return day.periods.contains { $0.id == change.id }
        }
    }

    func hasConflict(on day: PlanDay) -> Bool {
        day.periods.contains { page.conflicts.contains($0.id) }
            || facts(on: day).contains { page.factConflicts.contains($0.id) }
    }
}
