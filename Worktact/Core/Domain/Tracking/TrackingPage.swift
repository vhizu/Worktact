import Foundation

/// A read-only projection of one bounded interval, in a single database snapshot.
/// Facts linked to visible plans are included even if corrected outside the page.
struct TrackingPage: Sendable {
    let range: WorkInterval
    let plan: PlanWindow
    let shifts: [ActualShift]
    let exceptions: [PlanChange]
    let conflicts: Set<OccurrenceKey>
    let factConflicts: Set<UUID>
    let asOf: Date

    func summary(profile: UUID, night: NightBand? = nil, coverage: IntervalSet? = nil) throws -> WorkSummary {
        try WorkSummary(profile: profile, range: range, plan: plan, shifts: shifts, night: night, now: asOf,
                        coverage: coverage)
    }

    func linked(_ id: OccurrenceKey) -> ActualShift? {
        shifts.first { $0.planned?.id == id }
    }

    func actuals(in span: WorkInterval) -> [ActualShift] {
        actuals(in: IntervalSet([span]))
    }

    func actuals(in coverage: IntervalSet) -> [ActualShift] {
        shifts.filter { item in
            if case .skipped = item.phase { return item.planned.map { coverage.overlaps($0.span) } == true }
            if case .working(let start, _) = item.phase, start == asOf { return coverage.contains(start) }
            return item.elapsed(at: asOf).map(coverage.overlaps) == true
        }
    }
}

struct EditorSource: Sendable {
    let policy: TrackingPolicy
    let types: [ShiftTypeSnapshot]
    let resolver: PlanResolver
    let today: LocalDay
}

struct TrackingSnapshot: Sendable {
    let policies: [UUID: TrackingPolicy]
    let shifts: [ActualShift]
    let periods: [PlannedPeriod]
    let conflicts: Set<OccurrenceKey>
    let reminders: [TrackingReminder]
    let asOf: Date
    let refreshAt: Date

    func overview(profile: UUID, selectedID: UUID?) throws -> ShiftOverview {
        try ShiftOverview(profile: profile, selectedID: selectedID, shifts: shifts, periods: periods, now: asOf)
    }
}
