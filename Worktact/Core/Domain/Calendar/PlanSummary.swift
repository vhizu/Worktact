import Foundation

struct PlanSummary: Equatable, Sendable {
    /// Distinct occurrences touching the window, including incoming shifts.
    let count: Int
    /// Count starts to avoid recounting a shift on each day it touches.
    let starts: Int
    /// Elapsed time, unioned separately for each profile.
    let seconds: TimeInterval
    let conflictIDs: Set<OccurrenceKey>

    static let empty = PlanSummary(count: 0, starts: 0, seconds: 0, conflictIDs: [])

    /// All inputs are unique and overlap the same contiguous range. Two such
    /// periods conflict exactly when their clipped parts overlap.
    fileprivate static func measure(_ periods: [PlannedPeriod], in range: WorkInterval) throws -> Self {
        let byProfile = Dictionary(grouping: periods, by: { $0.id.profile })
        let durations = byProfile.values.map { group in
            IntervalSet(group.compactMap { $0.span.intersection(range) }).seconds
        }
        return Self(count: periods.count,
                    starts: periods.filter { range.contains($0.span.start) }.count,
                    seconds: durations.sorted().reduce(0, +),
                    conflictIDs: try PlanWindow.conflicts(in: periods))
    }
}

struct PlanDay: Identifiable, Equatable, Sendable {
    let id: LocalDay
    /// A civil date omitted by a zone transition has no real interval.
    let bounds: WorkInterval?
    /// Keep the original spans so editing a continuation targets the same shift.
    let periods: [PlannedPeriod]
    let summary: PlanSummary

    var isSkipped: Bool { bounds == nil }

    var continuationIDs: Set<OccurrenceKey> {
        guard let bounds else { return [] }
        return Set(periods.filter { $0.span.start < bounds.start }.map(\.id))
    }

    var continuesAfterIDs: Set<OccurrenceKey> {
        guard let bounds else { return [] }
        return Set(periods.filter { $0.span.end > bounds.end }.map(\.id))
    }
}

extension PlanWindow {
    fileprivate func uniquePeriods(in range: WorkInterval) throws -> [OccurrenceKey: PlannedPeriod] {
        var selected: [OccurrenceKey: PlannedPeriod] = [:]
        for item in periods where item.span.overlaps(range) {
            if let prior = selected[item.id], prior != item { throw PlanError.duplicate }
            selected[item.id] = item
        }
        return selected
    }

    /// The caller supplies the full resolver output covering the requested window.
    func summary(in range: WorkInterval) throws -> PlanSummary {
        let selected = try uniquePeriods(in: range)
        return try PlanSummary.measure(Array(selected.values), in: range)
    }

    /// Project one resolved month into the requested display zone, regardless
    /// of the individual work zones. No schedule rules are evaluated here.
    func month(containing day: LocalDay, zone: String) throws -> [PlanDay] {
        guard let timeZone = TimeZone(identifier: zone) else { throw PlanError.unknownZone }
        let calendar = WorkCalendar(timeZone: timeZone)
        var days: [(LocalDay, WorkInterval?)] = []
        for number in 1...31 {
            guard let date = LocalDay(year: day.year, month: day.month, day: number) else { continue }
            do {
                days.append((date, try calendar.dayInterval(on: date)))
            } catch WorkCalendar.ResolutionError.nonexistentDay {
                days.append((date, nil))
            }
        }
        let intervals = days.compactMap { $0.1 }
        guard let first = intervals.first, let last = intervals.last,
              let month = WorkInterval(start: first.start, end: last.end)
        else { throw PlanError.invalidRange }

        let sorted = try uniquePeriods(in: month).values.sorted { a, b in
            a.span.start == b.span.start ? a.id.storageKey < b.id.storageKey : a.span.start < b.span.start
        }
        return try days.map { date, bounds in
            guard let bounds else {
                return PlanDay(id: date, bounds: nil, periods: [], summary: .empty)
            }
            let items = sorted.filter { $0.span.overlaps(bounds) }
            let summary = try PlanSummary.measure(items, in: bounds)
            return PlanDay(id: date, bounds: bounds, periods: items, summary: summary)
        }
    }
}

/// Merge pages of a short preview (e.g. 14 days or a month) from one schedule
/// snapshot. Keeps the matching occurrences in memory for identity validation,
/// so use separate bounded requests when browsing years of history.
struct PlanSummaryAccumulator: Sendable {
    private let range: WorkInterval
    private var coverage = Set<WorkInterval>()
    private var selected: [OccurrenceKey: PlannedPeriod] = [:]

    init(in range: WorkInterval) {
        self.range = range
    }

    /// Pages may overlap, arrive out of order or be retried. Supply complete
    /// occurrences from the resolver, including shifts crossing a page boundary.
    mutating func append(_ window: PlanWindow, covering page: WorkInterval) throws {
        guard let covered = range.intersection(page) else { throw PlanError.invalidRange }
        let incoming = try window.uniquePeriods(in: covered)
        for (id, item) in incoming {
            if let prior = selected[id], prior != item { throw PlanError.duplicate }
        }
        selected.merge(incoming) { prior, _ in prior }
        coverage.insert(covered)
    }

    /// A hole in the supplied pages must never appear as a day off.
    func summary() throws -> PlanSummary {
        guard IntervalSet(Array(coverage)).spans == [range] else { throw PlanError.invalidRange }
        return try PlanSummary.measure(Array(selected.values), in: range)
    }
}
